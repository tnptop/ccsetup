#!/bin/bash
# Runnable check for opencode/mcp-reconnect/mcp-reconnect.sh. Usage: bash opencode/mcp-reconnect.test.sh
# Runs the script under /bin/bash (what launchd uses) against a fake `opencode` binary.
# Never touches the real opencode service, $HOME, or the real logs.

SCRIPT="${SCRIPT:-$(cd "$(dirname "$0")" && pwd)/mcp-reconnect/mcp-reconnect.sh}"
TMP=$(mktemp -d)
trap 'rm -r "$TMP"' EXIT

# Fake opencode. State lives in $FAKE:
#   locations.json         body of GET /api/debug/location (missing = route 404)
#   mcp/<dirname>.json     body of GET /api/mcp for that directory (basename of the dir)
#   connect-ok             server names whose connect flips them to "connected"
#   connect-auth           server names whose connect flips them to "needs_auth"
#   connect-gone           present = the connect route 404s
#   calls                  every call, one per line
cat > "$TMP/opencode" <<'FAKE'
#!/bin/bash
echo "$*" >> "$FAKE/calls"
[ "$1" = api ] || exit 2
method="$2"; path="$3"
dir_of() { local q="${1#*location%5Bdirectory%5D=}"; basename "$(printf '%b' "${q//%/\\x}")"; }
case "$method $path" in
  "get /api/debug/location")
    [ -f "$FAKE/locations.json" ] || { echo "HTTP 404 Not Found" >&2; exit 1; }
    cat "$FAKE/locations.json" ;;
  "get /api/mcp?"*)
    cat "$FAKE/mcp/$(dir_of "$path").json" ;;
  "post /api/experimental/mcp/"*)
    [ -f "$FAKE/connect-gone" ] && { echo "HTTP 404 Not Found" >&2; exit 1; }
    s="${path#/api/experimental/mcp/}"; s="${s%%/connect*}"
    f="$FAKE/mcp/$(dir_of "$path").json"
    new=""
    grep -qx "$s" "$FAKE/connect-ok" 2>/dev/null && new=connected
    grep -qx "$s" "$FAKE/connect-auth" 2>/dev/null && new=needs_auth
    if [ -n "$new" ]; then
      jq --arg s "$s" --arg st "$new" '.data |= map(if .name==$s then .status={status:$st} else . end)' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    fi ;;
  *) echo "HTTP 404 Not Found" >&2; exit 1 ;;
esac
FAKE
chmod +x "$TMP/opencode"

N=0; FAILED=0
t() { # t <note> <command...>: PASS when the command succeeds
  local note="$1"; shift; N=$((N+1))
  if "$@"; then echo "PASS $N $note"; else echo "FAIL $N $note"; FAILED=$((FAILED+1)); fi
}

# setup <case>: fresh fake state, logs and backoff; a live service pid (this shell).
setup() {
  C="$TMP/$1"; mkdir -p "$C/fake/mcp" "$C/logs" "$C/state" "$C/home"
  export FAKE="$C/fake" OMR_LOG_DIR="$C/logs" OMR_STATE_DIR="$C/state" OMR_OPENCODE="$TMP/opencode"
  export OMR_SERVICE_JSON="$C/service.json" OMR_NOTIFY=0 OMR_NET_ID=net-a OMR_NOW=1000 HOME="$C/home"
  echo "{\"pid\": $$}" > "$OMR_SERVICE_JSON"
  echo '[{"directory":"/work/proj"}]' > "$FAKE/locations.json"
  LOG="$C/logs/opencode-mcp-reconnect.log"; STATUS="$C/logs/opencode-mcp-reconnect.status"
}
mcp() { # mcp <name>:<status> ...: write the server list for /work/proj
  local items="" a
  for a in "$@"; do items="$items{\"name\":\"${a%%:*}\",\"status\":{\"status\":\"${a#*:}\",\"error\":\"getaddrinfo ENOTFOUND x\"}},"; done
  echo "{\"location\":{\"directory\":\"/work/proj\"},\"data\":[${items%,}]}" > "$FAKE/mcp/proj.json"
}
run() { /bin/bash "$SCRIPT" > "$C/out" 2>&1; RC=$?; }
connects() { grep -c '/connect' "$FAKE/calls" 2>/dev/null || true; }

# --- only failed servers are reconnected; success is logged, exit 0 ---
setup ok; mcp a:failed b:connected c:disabled d:needs_auth e:pending; echo a > "$FAKE/connect-ok"
run
t "exit 0 on success" test "$RC" = 0
t "one connect call, for the failed server only" test "$(connects)" = 1 -a -n "$(grep '/mcp/a/connect' "$FAKE/calls")"
t "log has reconnected server=a" grep -q 'level=INFO message="reconnected" server="a"' "$LOG"
t "status says ok, reconnected 1" grep -qx 'result=ok' "$STATUS"
t "status detail" grep -qx 'detail=reconnected 1' "$STATUS"
t "nothing printed to stdout/stderr" test ! -s "$C/out"
t "directory is URL-encoded in the query" grep -q 'location%5Bdirectory%5D=%2Fwork%2Fproj' "$FAKE/calls"

# --- service not registered / not running: no api call, skipped, logged once ---
setup nosvc; mcp a:failed; rm "$OMR_SERVICE_JSON"
run; run
t "no service: exit 0" test "$RC" = 0
t "no service: no opencode call at all" test ! -e "$FAKE/calls"
t "no service: status skipped" grep -qx 'result=skipped' "$STATUS"
t "no service: logged once over two runs" test "$(grep -c 'not registered' "$LOG")" = 1
setup deadsvc; mcp a:failed; echo '{"pid": 999999}' > "$OMR_SERVICE_JSON"
run
t "dead pid: no opencode call" test ! -e "$FAKE/calls"
t "dead pid: status skipped" grep -qx 'result=skipped' "$STATUS"

# --- still failed after connect: WARN + backoff; due again after the delay ---
setup backoff; mcp a:failed
run
t "first failure: exit 0 (WARN, not ERROR)" test "$RC" = 0
t "first failure: WARN with attempts=1 retry_in=60s" grep -q 'level=WARN message="reconnect failed, will retry" server="a".*attempts="1" retry_in="60s"' "$LOG"
run
t "within backoff: no new connect" test "$(connects)" = 1
OMR_NOW=1061 run
t "after 60 s: connect again" test "$(connects)" = 2
t "second failure doubles the delay" grep -q 'attempts="2" retry_in="120s"' "$LOG"
OMR_NET_ID=net-b OMR_NOW=1062 run
t "network change: backoff reset, connect at once" test "$(connects)" = 3
t "network change logged" grep -q 'message="network changed, backoff reset"' "$LOG"

# --- persistent failure turns into an ERROR, exit 1 ---
setup persist; mcp a:failed; export OMR_ERROR_AFTER=3
for now in 1000 1100 1300; do OMR_NOW=$now run; done
t "3rd failed attempt: exit 1" test "$RC" = 1
t "ERROR reconnect keeps failing, with hint" grep -q 'level=ERROR message="reconnect keeps failing" server="a".*attempts="3".*hint=' "$LOG"
t "status says error" grep -qx 'result=error' "$STATUS"
t "status names the failing server and folder" grep -qx 'failing=a in /work/proj' "$STATUS"

# --- between retries: still error, no new ERROR line; one notification per incident ---
# Backoff after the 3rd attempt (t=1300) is 240 s, so 1400 is a skipped run and 1540 the 4th try.
setup notify; mcp a:failed; export OMR_ERROR_AFTER=3 OMR_NOTIFY=1
mkdir -p "$HOME/.opencode/bin"   # the script puts this first on PATH: a fake osascript
printf '#!/bin/bash\necho "$*" >> "%s"\n' "$C/notes" > "$HOME/.opencode/bin/osascript"; chmod +x "$HOME/.opencode/bin/osascript"
for now in 1000 1100 1300 1400; do OMR_NOW=$now run; done
t "skipped run while failing: exit 1" test "$RC" = 1
t "skipped run while failing: status still error" grep -qx 'result=error' "$STATUS"
t "skipped run while failing: failing= names the server" grep -qx 'failing=a in /work/proj' "$STATUS"
t "skipped run while failing: detail names the server" grep -q '^detail=reconnect keeps failing: a in /work/proj' "$STATUS"
t "skipped run: no new ERROR line" test "$(grep -c 'level=ERROR' "$LOG")" = 1
OMR_NOW=1540 run; OMR_NOW=1600 run
t "4th failed try logs a 2nd ERROR" test "$(grep -c 'level=ERROR' "$LOG")" = 2
t "one notification for the whole incident" test "$(wc -l < "$C/notes" | tr -d ' ')" = 1
echo a > "$FAKE/connect-ok"; OMR_NOW=5000 run
t "server back: exit 0, result ok" test "$RC" = 0 -a -n "$(grep -x 'result=ok' "$STATUS")"
t "server back: failing= is empty" grep -qx 'failing=' "$STATUS"
rm "$FAKE/connect-ok"; mcp a:failed
for now in 6000 6100 6300; do OMR_NOW=$now run; done
t "new incident after recovery notifies again" test "$(wc -l < "$C/notes" | tr -d ' ')" = 2

# --- network change while past the error limit: still error, no 2nd notification, short wait ---
# A network change keeps the failure count but restarts the delay ladder at BASE_DELAY.
setup netchange; mcp a:failed; export OMR_ERROR_AFTER=3 OMR_NOTIFY=1
mkdir -p "$HOME/.opencode/bin"
printf '#!/bin/bash\necho "$*" >> "%s"\n' "$C/notes" > "$HOME/.opencode/bin/osascript"; chmod +x "$HOME/.opencode/bin/osascript"
for now in 1000 1100 1300; do OMR_NOW=$now run; done
export OMR_NET_ID=net-b; OMR_NOW=1400 run
t "network change past the limit: connect at once" test "$(connects)" = 4
t "network change past the limit: exit 1" test "$RC" = 1
t "network change past the limit: status still error" grep -qx 'result=error' "$STATUS"
t "network change past the limit: failing= names the server" grep -qx 'failing=a in /work/proj' "$STATUS"
t "network change past the limit: count kept, wait back to 60 s" grep -q 'level=ERROR message="reconnect keeps failing" server="a".*attempts="4" retry_in="60s"' "$LOG"
OMR_NOW=1461 run
t "after a network change the delay doubles again" grep -q 'attempts="5" retry_in="120s"' "$LOG"
OMR_NOW=1581 run   # with a reset count, this 3rd try after the change would notify again
t "network change past the limit: one notification in total" test "$(wc -l < "$C/notes" | tr -d ' ')" = 1

# --- a 2-value backoff file (written before the network-change fix) still works ---
setup legacy; mcp a:failed; export OMR_ERROR_AFTER=3 OMR_NOTIFY=0
for now in 1000 1100 1300; do OMR_NOW=$now run; done
for f in "$OMR_STATE_DIR"/backoff-*; do read -r n next _ < "$f"; echo "$n $next" > "$f"; done
OMR_NOW=1400 run
t "2-value file: waits until its time" test "$(connects)" = 3
OMR_NOW=1540 run
t "2-value file: delay from the full count" grep -q 'attempts="4" retry_in="480s"' "$LOG"

# --- a folder opencode no longer loads does not keep the result at error ---
setup evict; mcp a:failed; export OMR_NOTIFY=0
for now in 1000 1100 1300; do OMR_NOW=$now run; done
echo '[]' > "$FAKE/locations.json"; OMR_NOW=1400 run
t "folder unloaded: exit 0, result ok" test "$RC" = 0 -a -n "$(grep -x 'result=ok' "$STATUS")"
unset OMR_ERROR_AFTER

# --- needs sign-in after connect: ERROR naming the human step ---
setup auth; mcp a:failed; echo a > "$FAKE/connect-auth"
run
t "needs_auth: exit 1" test "$RC" = 1
t "needs_auth: ERROR tells to run /mcps" grep -q 'message="server needs sign-in" server="a".*hint="a human must run /mcps' "$LOG"

# --- endpoints gone (opencode changed its API): ERROR with the removal hint ---
setup gone1; mcp a:failed; rm "$FAKE/locations.json"
run
t "location endpoint gone: exit 1" test "$RC" = 1
t "location endpoint gone: ERROR + #52237 hint" grep -q 'level=ERROR message="location list endpoint missing".*52237' "$LOG"
setup gone2; mcp a:failed; touch "$FAKE/connect-gone"
run
t "connect endpoint gone: exit 1" test "$RC" = 1
t "connect endpoint gone: ERROR" grep -q 'level=ERROR message="connect endpoint missing"' "$LOG"

# --- missing opencode binary ---
setup nobin; mcp a:failed; export OMR_OPENCODE="$C/nope"
run
t "no opencode: exit 1 + ERROR" test "$RC" = 1 -a -n "$(grep 'message="opencode binary not found"' "$LOG")"

# --- log values with quotes and newlines stay on one line ---
setup quote; mcp a:failed
jq '.data[0].status.error = "bad \"x\"\nline2"' "$FAKE/mcp/proj.json" > "$FAKE/x" && mv "$FAKE/x" "$FAKE/mcp/proj.json"
run
t "quoted error kept on one line" grep -q 'error="bad \\"x\\"\\nline2"' "$LOG"
t "every log line starts with timestamp=" test -z "$(grep -v '^timestamp=' "$LOG")"

# --- the plist is valid and points at the installed script ---
PLIST="$(dirname "$SCRIPT")/com.ccsetup.opencode-mcp-reconnect.plist"
t "plist passes plutil -lint" plutil -lint -s "$PLIST"
t "plist runs the installed script path" grep -q '$HOME/.config/opencode/mcp-reconnect/mcp-reconnect.sh' "$PLIST"

echo "$N checks, $FAILED failed"
[ "$FAILED" = 0 ]
