#!/bin/bash
# opencode-mcp-reconnect: reconnect opencode MCP servers that are stuck in "failed".
#
# Why: after the Mac wakes, the opencode service tries each MCP server once while
# DNS is still down, marks it "failed", and never retries (upstream issue
# anomalyco/opencode#52237, fix PR #54378). Remove this watcher once that ships.
#
# Run by the LaunchAgent com.ccsetup.opencode-mcp-reconnect: every 60 s, on
# network change, and at login. Safe to run by hand: bash mcp-reconnect.sh
#
# Read these to see what it did (key=value lines, newest last):
#   ~/Library/Logs/ccsetup/opencode-mcp-reconnect.log     every action and error
#   ~/Library/Logs/ccsetup/opencode-mcp-reconnect.status  the last run's result
# Exit code: 0 = ok or skipped, 1 = an error was logged.
#
# Must stay compatible with /bin/bash 3.2 (the bash launchd runs on macOS).
set -uo pipefail

LOG_DIR="${OMR_LOG_DIR:-$HOME/Library/Logs/ccsetup}"
LOG="$LOG_DIR/opencode-mcp-reconnect.log"
STATUS="$LOG_DIR/opencode-mcp-reconnect.status"
STATE_DIR="${OMR_STATE_DIR:-$HOME/.local/state/ccsetup/opencode-mcp-reconnect}"
SERVICE_JSON="${OMR_SERVICE_JSON:-$HOME/.local/state/opencode/service.json}"
BASE_DELAY="${OMR_BASE_DELAY:-60}"      # first backoff step, seconds
MAX_DELAY="${OMR_MAX_DELAY:-1800}"      # backoff cap, seconds
ERROR_AFTER="${OMR_ERROR_AFTER:-5}"     # failed attempts in a row before a WARN becomes an ERROR
API_TIMEOUT="${OMR_API_TIMEOUT:-90}"    # seconds per `opencode api` call (local servers can take 10 s+ to start)
LOG_MAX_BYTES=524288
# launchd gives agents PATH=/usr/bin:/bin:/usr/sbin:/sbin; add the usual opencode install dirs.
export PATH="$HOME/.opencode/bin:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

GONE_HINT="opencode changed or removed this API. Check whether anomalyco/opencode#52237 is fixed in the installed version; if so, remove this watcher (ccsetup install.sh pairs + LaunchAgent), else update mcp-reconnect.sh to the new endpoint."

ERRORS=0; WARNS=0; RECONNECTED=0; RESULT=ok; DETAIL=""
FAILING=""   # "server in dir; ..." for servers past ERROR_AFTER tries, from this run's live list
now() { echo "${OMR_NOW:-$(date +%s)}"; }

# log LEVEL message [key=value ...]: one opencode-style line; every value is quoted.
log() {
  local level="$1" msg="$2" kv k v line; shift 2
  line="timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ) level=$level message=\"$msg\""
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    v="${v//\\/\\\\}"; v="${v//\"/\\\"}"; v="${v//$'\n'/\\n}"
    line="$line $k=\"$v\""
  done
  printf '%s\n' "$line" >> "$LOG"
}
error() { ERRORS=$((ERRORS + 1)); RESULT=error; DETAIL="$1"; log ERROR "$@"; }
warn()  { WARNS=$((WARNS + 1)); log WARN "$@"; }

write_status() {
  local tmp="$STATUS.tmp"
  {
    echo "last_run=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "result=$RESULT"
    echo "errors=$ERRORS warnings=$WARNS reconnected=$RECONNECTED"
    echo "detail=$DETAIL"
    echo "failing=${FAILING%; }"
    echo "log=$LOG"
  } > "$tmp" && mv "$tmp" "$STATUS"
}

# notify: a macOS banner, only when the result turns into an error. A server that keeps
# failing keeps result=error between retries, so one incident gives one banner.
notify() {
  [ "${OMR_NOTIFY:-1}" = 1 ] || return 0
  [ "$PREV_RESULT" = error ] && return 0
  command -v osascript >/dev/null 2>&1 || return 0
  osascript -e "display notification \"$(printf '%s' "$DETAIL" | tr -d '"\\' | cut -c1-180) - see $LOG\" with title \"opencode MCP reconnect failed\"" >/dev/null 2>&1 || true
}

finish() {
  write_status
  [ "$RESULT" = error ] && notify
  [ "$RESULT" = error ] && exit 1
  exit 0
}

# log_once KEY LEVEL message ...: log only when KEY's value differs from the last run.
# Keeps a 60 s loop from writing the same "skipped" line all day.
log_once() {
  local key="$1"; shift
  local f="$STATE_DIR/once-${key%%=*}" val="${key#*=}"
  [ -f "$f" ] && [ "$(cat "$f")" = "$val" ] && return 0
  printf '%s' "$val" > "$f"
  log "$@"
}

# run_timeout SECS cmd...: run cmd, kill it after SECS. The watchdog's output goes to
# /dev/null so a $(...) around this call does not wait for the watchdog's sleep.
run_timeout() {
  local secs="$1" pid w rc; shift
  "$@" & pid=$!
  ( sleep "$secs"; kill -TERM "$pid" ) >/dev/null 2>&1 &
  w=$!
  wait "$pid"; rc=$?
  kill "$w" >/dev/null 2>&1; wait "$w" 2>/dev/null
  return "$rc"
}

# api METHOD PATH: sets API_OUT (stdout), API_ERR (stderr), returns opencode's exit code.
api() {
  local errf rc
  errf=$(mktemp "${TMPDIR:-/tmp}/omr-err.XXXXXX")
  API_OUT=$(run_timeout "$API_TIMEOUT" "$OPENCODE" api "$@" 2>"$errf"); rc=$?
  API_ERR=$(cat "$errf"); rm -f "$errf"
  [ "$rc" = 143 ] && API_ERR="timed out after ${API_TIMEOUT}s ${API_ERR}"
  return "$rc"
}
# api_gone: true when the last call hit a route that does not exist (plain 404, no JSON body).
api_gone() { case "$API_ERR" in *"404"*) [ -z "$API_OUT" ] ;; *) return 1 ;; esac; }

uri() { jq -rn --arg v "$1" '$v|@uri'; }
key_of() { printf '%s|%s' "$1" "$2" | cksum | tr ' ' '-'; }

# Backoff state, one file per (directory, server):
#   "<failed attempts> <next allowed epoch> <attempts at the last network change>"
# The attempt count decides WARN vs ERROR; the delay doubles per attempt since the last
# network change. Files from before the third field read it as 0.
backoff_due() {
  local f="$STATE_DIR/backoff-$1" n next base
  [ -f "$f" ] || return 0
  read -r n next base < "$f" || return 0
  [ "$(now)" -ge "${next:-0}" ]
}
backoff_count() { local f="$STATE_DIR/backoff-$1" n next base; [ -f "$f" ] && read -r n next base < "$f" && echo "${n:-0}" || echo 0; }
backoff_fail() {
  local f="$STATE_DIR/backoff-$1" n=0 next base=0 delay i=1
  [ -f "$f" ] && read -r n next base < "$f"
  n=$(( ${n:-0} + 1 )); base="${base:-0}"
  delay="$BASE_DELAY"
  while [ "$i" -lt "$((n - base))" ] && [ "$delay" -lt "$MAX_DELAY" ]; do delay=$((delay * 2)); i=$((i + 1)); done
  [ "$delay" -gt "$MAX_DELAY" ] && delay="$MAX_DELAY"
  echo "$n $(( $(now) + delay )) $base" > "$f"
  echo "$n $delay"
}
# backoff_net_reset: a new network makes every server due now and restarts its delay
# ladder, but keeps its attempt count, so a server past ERROR_AFTER stays an error.
backoff_net_reset() {
  local f n next base
  for f in "$STATE_DIR"/backoff-*; do
    [ -f "$f" ] || continue
    if read -r n next base < "$f" && [ -n "$n" ]; then echo "$n 0 $n" > "$f"; else rm -f "$f"; fi
  done
}
backoff_clear() { rm -f "$STATE_DIR/backoff-$1"; }

# --- setup -------------------------------------------------------------------
mkdir -p "$LOG_DIR" "$STATE_DIR" || { echo "mcp-reconnect: cannot create $LOG_DIR or $STATE_DIR" >&2; exit 1; }
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt "$LOG_MAX_BYTES" ]; then mv -f "$LOG" "$LOG.1"; fi
PREV_RESULT=$(sed -n 's/^result=//p' "$STATUS" 2>/dev/null)

command -v jq >/dev/null 2>&1 || { error "jq not found" hint="brew install jq" path="$PATH"; finish; }
OPENCODE="${OMR_OPENCODE:-$(command -v opencode || true)}"
[ -n "$OPENCODE" ] && [ -x "$OPENCODE" ] || { error "opencode binary not found" hint="install opencode, or add its dir to PATH in mcp-reconnect.sh" path="$PATH"; finish; }

# opencode api starts the service when none runs; never do that. Check its registration first.
if [ ! -f "$SERVICE_JSON" ]; then
  log_once "service=absent" INFO "opencode service not registered, skipping" file="$SERVICE_JSON"
  RESULT=skipped; DETAIL="service not running"; finish
fi
SVC_PID=$(jq -r '.pid // empty' "$SERVICE_JSON" 2>/dev/null) || { error "cannot parse service registration" file="$SERVICE_JSON" hint="opencode changed service.json; update mcp-reconnect.sh"; finish; }
if [ -z "$SVC_PID" ] || ! kill -0 "$SVC_PID" 2>/dev/null; then
  log_once "service=down" INFO "opencode service not running, skipping" pid="$SVC_PID"
  RESULT=skipped; DETAIL="service not running"; finish
fi
log_once "service=$SVC_PID" INFO "opencode service found" pid="$SVC_PID"

# A new network (wake, Wi-Fi switch, VPN) gives every failed server a fresh try now.
NET_ID="${OMR_NET_ID:-$(scutil --nwi 2>/dev/null | cksum | tr ' ' '-')}"
if [ "$NET_ID" != "$(cat "$STATE_DIR/net-id" 2>/dev/null)" ]; then
  printf '%s' "$NET_ID" > "$STATE_DIR/net-id"
  backoff_net_reset
  log INFO "network changed, backoff reset"
fi

# --- reconnect ---------------------------------------------------------------
if ! api get /api/debug/location; then
  if api_gone; then error "location list endpoint missing" endpoint="/api/debug/location" hint="$GONE_HINT"
  else error "cannot list opencode locations" endpoint="/api/debug/location" stderr="$API_ERR" hint="check: opencode service status; tail ~/.local/share/opencode/log/opencode.log"; fi
  finish
fi
DIRS=$(printf '%s' "$API_OUT" | jq -r '.[].directory // empty' 2>/dev/null) || { error "unexpected location list" body="${API_OUT:0:300}" hint="$GONE_HINT"; finish; }

while IFS= read -r dir; do
  [ -n "$dir" ] || continue
  qs="location%5Bdirectory%5D=$(uri "$dir")"
  if ! api get "/api/mcp?$qs"; then
    if api_gone; then error "MCP list endpoint missing" endpoint="/api/mcp" hint="$GONE_HINT"; finish; fi
    error "cannot list MCP servers" directory="$dir" stderr="$API_ERR"; continue
  fi
  LIST="$API_OUT"
  rows=$(printf '%s' "$LIST" | jq -r '.data[] | [.name, .status.status] | @tsv' 2>/dev/null) || { error "unexpected MCP list" directory="$dir" body="${LIST:0:300}" hint="$GONE_HINT"; continue; }

  attempted=""
  while IFS=$'\t' read -r name status; do
    [ -n "$name" ] || continue
    k=$(key_of "$dir" "$name")
    case "$status" in
      connected) backoff_clear "$k" ;;
      failed)
        if ! backoff_due "$k"; then
          # Waiting for the next try. Still failing, so keep the result at error (logged once, at the try).
          [ "$(backoff_count "$k")" -ge "$ERROR_AFTER" ] && FAILING="$FAILING$name in $dir; "
          continue
        fi
        log INFO "reconnecting" server="$name" directory="$dir" error="$(printf '%s' "$LIST" | jq -r --arg n "$name" '.data[] | select(.name==$n) | .status.error // ""')"
        if api post "/api/experimental/mcp/$(uri "$name")/connect?$qs"; then
          attempted="$attempted$name"$'\n'
        elif api_gone; then
          error "connect endpoint missing" endpoint="/api/experimental/mcp/{server}/connect" hint="$GONE_HINT"; finish
        else
          attempted="$attempted$name"$'\n'   # the re-list below records the failure
          log WARN "connect call failed" server="$name" directory="$dir" stderr="$API_ERR" body="${API_OUT:0:300}"
        fi
        ;;
    esac
  done <<< "$rows"

  [ -n "$attempted" ] || continue
  # Confirm with a fresh list: connect returns an empty body either way.
  if ! api get "/api/mcp?$qs"; then error "cannot re-list MCP servers after connect" directory="$dir" stderr="$API_ERR"; continue; fi
  AFTER="$API_OUT"
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    k=$(key_of "$dir" "$name")
    st=$(printf '%s' "$AFTER" | jq -r --arg n "$name" '.data[] | select(.name==$n) | .status.status' 2>/dev/null)
    er=$(printf '%s' "$AFTER" | jq -r --arg n "$name" '.data[] | select(.name==$n) | .status.error // ""' 2>/dev/null)
    case "$st" in
      connected|pending)
        backoff_clear "$k"; RECONNECTED=$((RECONNECTED + 1))
        log INFO "reconnected" server="$name" directory="$dir" status="$st" ;;
      needs_auth)
        backoff_clear "$k"
        error "server needs sign-in" server="$name" directory="$dir" hint="a human must run /mcps in opencode and sign in to $name" ;;
      *)
        set -- $(backoff_fail "$k")   # sets $1 = attempts, $2 = next delay
        if [ "$1" -ge "$ERROR_AFTER" ]; then
          FAILING="$FAILING$name in $dir; "
          error "reconnect keeps failing" server="$name" directory="$dir" attempts="$1" retry_in="${2}s" status="$st" error="$er" hint="not a sleep/DNS blip; check the server: opencode mcp list, tail ~/.local/share/opencode/log/opencode.log"
        else
          warn "reconnect failed, will retry" server="$name" directory="$dir" attempts="$1" retry_in="${2}s" status="$st" error="$er"
        fi ;;
    esac
  done <<< "$attempted"
done <<< "$DIRS"

if [ -n "$FAILING" ]; then
  RESULT=error
  # Name the servers in detail (and so in the banner), unless another error set its own detail.
  case "$DETAIL" in ""|"reconnect keeps failing") DETAIL="reconnect keeps failing: ${FAILING%; }" ;; esac
fi
[ "$RESULT" = ok ] && [ "$RECONNECTED" -gt 0 ] && DETAIL="reconnected $RECONNECTED"
finish
