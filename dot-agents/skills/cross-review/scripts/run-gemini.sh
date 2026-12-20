#!/usr/bin/env bash
# Run Gemini 4 Neon as a read-only code reviewer through the Antigravity CLI `agy`.
# Used by the code-reviewer-gemini agent. The agent runs agy only through this script.
# Installed path: ~/.agents/skills/cross-review/scripts/run-gemini.sh
#
# Usage: run-gemini.sh preflight [--scratch <dir>]
#        run-gemini.sh run    --scratch <dir> --repo <dir>
#        run-gemini.sh resume --scratch <dir> --repo <dir> --ws <dir> --conversation <id>
#
# preflight  Makes the scratch dir (with mktemp -d when --scratch is empty or absent), then checks the
#            agy binary and the quota. `agy usage --json` takes about 4 s and uses no quota.
#            Prints SCRATCH=<dir>, then "PREFLIGHT OK" (exit 0) or "PREFLIGHT FAILED: <reason>" (exit 1).
#            The quota check reads only the "Gemini Models" group. Without that group it prints
#            "quota not checked: <reason>" and goes on: a run with no quota fails with RUN FAILED anyway.
# run        Sends <scratch>/gemini-prompt.md to Gemini from a new empty workspace <scratch>/agy-ws-*.
# resume     Sends <scratch>/gemini-followup.md to conversation <id>, from the workspace of the run.
#
# run and resume write the output schema, fingerprint the repo before and after, and copy
# structured_output to a findings file. run writes <scratch>/gemini-findings.json. resume writes
# <scratch>/gemini-followup-findings.json and never touches gemini-findings.json, so a partial answer
# never replaces the full report. A run without structured_output leaves its file as it was. They print WS=<workspace>, the agy path and version, exit=<agy exit code>, the fields of the
# agy output, "RUN OK" or "RUN FAILED: <reason>" (then the stderr log), "repo unchanged" or
# "REPO CHANGED:", and "workspace empty" or "WORKSPACE NOT EMPTY:". Exit 0 only for RUN OK with nothing
# changed. When agy cannot run (binary missing, no workspace), they print "RUN FAILED: <reason>" and
# exit 1. A wrong call exits 2 with "run-gemini: <reason>" on stderr, before agy runs.
#
# Read-only rules. Each one was a real bug:
#   - Only the exact write_file(*) form blocks writes. write_file, write_file(/**), and
#     write_file(<dir>/**) were tested and do not. Never change the RO string.
#   - The settings apply to one session and are never saved. So the resume passes them again:
#     without them a resumed session runs with default permissions, which allow writes.
#   - agy treats its working directory as the workspace. So it runs from a new empty directory,
#     never from the repo, and the repo is never added as a workspace directory.
#   - No sandbox flag: it auto-approves shell commands (a test run created a git branch in the repo).
#     No plan mode: headless, it denies reads and ends after one turn. No skip-permissions flag.
#   - The print timeout of 570 s ends the run 30 s before the 600 s cap on one shell call,
#     so the checks after the run still happen.
#   - The prompt goes in one argument as --print="$(cat ...)": agy has no stdin input for text prompts.
#     The = form keeps a prompt that starts with "-" from being read as a flag.
#   - git status alone misses an edit to a file that was already modified or untracked.
#     So the fingerprint also hashes the content.
#   - No "set -e" and no "pipefail": on a detached HEAD, or with a deleted file, a fingerprint command
#     exits non-zero, and that must not stop the script or fake a change.
set -u

die() { echo "run-gemini: $*" >&2; exit 2; }        # the call was wrong
fail() {                                             # the call was right, but agy cannot run
  if [ "$MODE" = preflight ]; then echo "PREFLIGHT FAILED: $*"; else echo "RUN FAILED: $*"; fi; exit 1; }
usage() { sed -n '6,8p' "$0" | sed 's/^# //'; }

MODE="${1:-}"; [ $# -eq 0 ] || shift
SCRATCH="" REPO="" WS="" CONV=""
while [ $# -gt 0 ]; do
  case "$1" in
    --scratch|--repo|--ws|--conversation)
      [ $# -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --scratch) SCRATCH="$2" ;; --repo) REPO="$2" ;; --ws) WS="$2" ;; --conversation) CONV="$2" ;;
      esac
      shift 2 ;;
    *) die "unknown argument: $1" ;;
  esac
done

AGY="$(command -v agy || echo "$HOME/.local/bin/agy")"
RO='{"permissions":{"allow":["read_file(*)"],"deny":["write_file(*)","command(*)"]}}'

# fp: the repo fingerprint. The refs (HEAD, its branch, a hash of every ref, so a new or moved branch
# or tag shows), the status, and the content (a hash of the diff and of each untracked and modified file).
fp() {
  git -C "$REPO" rev-parse HEAD; git -C "$REPO" symbolic-ref -q HEAD; git -C "$REPO" for-each-ref | shasum
  git -C "$REPO" status --porcelain; git -C "$REPO" diff HEAD | shasum
  (cd "$REPO" && git -c core.quotePath=false ls-files -z --others --modified --exclude-standard | xargs -0 shasum 2>/dev/null)
}

preflight() {
  if [ -z "$SCRATCH" ]; then SCRATCH="$(mktemp -d)" || fail "cannot make a scratch dir with mktemp -d"; fi
  mkdir -p "$SCRATCH" 2>/dev/null || fail "cannot make the scratch dir: $SCRATCH"
  SCRATCH="$(cd "$SCRATCH" && pwd)"; echo "SCRATCH=$SCRATCH"
  [ -x "$AGY" ] || fail "agy binary not found: $AGY"
  echo "agy=$AGY version=$("$AGY" --version 2>&1 | head -n 1)"
  local rc=0
  "$AGY" usage --json > "$SCRATCH/gemini-usage.json" 2>&1 || rc=$?
  python3 -I - "$SCRATCH/gemini-usage.json" "$rc" <<'PY'
import json, sys
path, rc = sys.argv[1], sys.argv[2]
text = open(path, encoding="utf-8", errors="replace").read()
def fail(reason):
    print(text.strip())
    print("PREFLIGHT FAILED: " + reason)
    sys.exit(1)
if rc != "0":
    fail("agy usage exit code %s" % rc)
try:
    data = json.loads(text)
    status = data["status"]
    buckets = [(g["name"], b["window"], b["remaining_fraction"], b.get("reset_time", ""))
               for g in data["command"]["data"]["groups"] for b in g["buckets"]]
except (ValueError, KeyError, TypeError) as error:
    fail("agy usage output not understood: %r" % error)
if status != "SUCCESS":
    fail("agy usage status is %s" % status)
for bucket in buckets:
    print(*bucket)
gemini = [b for b in buckets if b[0] == "Gemini Models"]
if not gemini:
    print("quota not checked: no Gemini Models group in agy usage")
for name, window, remaining, reset in gemini:
    if isinstance(remaining, bool) or not isinstance(remaining, (int, float)):
        fail("agy usage output not understood: remaining_fraction %r in the %s window" % (remaining, window))
    if remaining <= 0:
        print("PREFLIGHT FAILED: quota exhausted: %s, %s window, resets %s" % (name, window, reset or "unknown"))
        sys.exit(1)
print("PREFLIGHT OK")
PY
}

review() {
  [ -n "$SCRATCH" ] && [ -d "$SCRATCH" ] || die "--scratch must be an existing directory: run preflight first"
  SCRATCH="$(cd "$SCRATCH" && pwd)"
  [ -n "$REPO" ] || die "--repo is required"
  REPO="$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)" || die "not a git work tree: $REPO"
  [ -x "$AGY" ] || fail "agy binary not found: $AGY"
  local TARGET
  if [ "$MODE" = run ]; then
    [ -z "$WS$CONV" ] || die "run takes no --ws and no --conversation"
    [ -f "$SCRATCH/gemini-prompt.md" ] || die "prompt file not found: $SCRATCH/gemini-prompt.md"
    TARGET="$SCRATCH/gemini-findings.json"
    WS="$(mktemp -d "$SCRATCH/agy-ws-XXXXXX" 2>/dev/null)" || fail "cannot make the workspace in $SCRATCH"
  else
    [ -n "$CONV" ] || die "--conversation is required"
    [ -n "$WS" ] && [ -d "$WS" ] || die "--ws must be the workspace of the run"
    [ -f "$SCRATCH/gemini-followup.md" ] || die "follow-up file not found: $SCRATCH/gemini-followup.md"
    TARGET="$SCRATCH/gemini-followup-findings.json"
  fi

  # The schema is generic, so the output format of any review skill fits in it.
  cat > "$SCRATCH/gemini-schema.json" <<'JSON'
{
  "type": "object",
  "required": ["summary", "checked_fine", "not_checked", "findings"],
  "properties": {
    "summary": {"type": "string"},
    "checked_fine": {"type": "array", "items": {"type": "string"}},
    "not_checked": {"type": "array", "items": {"type": "string"}},
    "spec_note": {"type": "string"},
    "omitted": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["section", "severity", "count"],
        "properties": {
          "section": {"type": "string"},
          "severity": {"type": "string"},
          "count": {"type": "integer", "minimum": 1}
        }
      }
    },
    "findings": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["id", "severity", "tags", "file", "line", "problem", "why", "evidence_type"],
        "properties": {
          "id": {"type": "string"},
          "severity": {"type": "string"},
          "tags": {"type": "array", "items": {"type": "string"}},
          "file": {"type": "string"},
          "line": {"type": "integer", "minimum": 1},
          "problem": {"type": "string"},
          "why": {"type": "string"},
          "impact": {"type": "string"},
          "example": {"type": "string"},
          "fix": {"type": "string"},
          "evidence_type": {"type": "string", "enum": ["quoted", "inferred"]},
          "evidence": {"type": "string"}
        }
      }
    }
  }
}
JSON

  local OUT="$SCRATCH/gemini-last.json" LOG="$SCRATCH/gemini-run.log" rc=0 bad=0 changes left
  echo "WS=$WS"
  echo "agy=$AGY version=$("$AGY" --version 2>&1 | head -n 1) model=gemini-4-neon-high"
  fp > "$SCRATCH/gemini-fp-before.txt"
  if [ "$MODE" = run ]; then
    (cd "$WS" && "$AGY" --model gemini-4-neon-high --output-format json --print-timeout 570s \
      --settings "$RO" --json-schema "$SCRATCH/gemini-schema.json" --print="$(cat "$SCRATCH/gemini-prompt.md")") > "$OUT" 2> "$LOG" || rc=$?
  else
    (cd "$WS" && "$AGY" --conversation "$CONV" --model gemini-4-neon-high --output-format json --print-timeout 570s \
      --settings "$RO" --json-schema "$SCRATCH/gemini-schema.json" --print="$(cat "$SCRATCH/gemini-followup.md")") > "$OUT" 2> "$LOG" || rc=$?
  fi
  echo "exit=$rc"
  fp > "$SCRATCH/gemini-fp-after.txt"

  # With --output-format json, agy returns {conversation_id, status, response, structured_output,
  # duration_seconds, usage, denied_actions?, error?}. --json-schema puts the object in structured_output
  # (response holds the same object as a string). A failed run must not wipe the last good report.
  python3 -I - "$OUT" "$TARGET" "$rc" <<'PY' || bad=1
import json, os, sys
out, target, rc = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    d = json.load(open(out))
    if not isinstance(d, dict):
        raise ValueError("not a JSON object")
except (OSError, ValueError) as error:
    d = {"error": "agy output is not JSON: %s" % error}
s = d.get("structured_output")
print("status=%s" % d.get("status"))
print("conversation_id=%s" % d.get("conversation_id"))
print("duration_seconds=%s" % d.get("duration_seconds"))
print("usage=%s" % json.dumps(d.get("usage")))
print("denied_actions=%s" % json.dumps(d.get("denied_actions", "not reported")))
print("error=%s" % d.get("error", ""))
if isinstance(s, dict):
    with open(target + ".tmp", "w") as handle:
        json.dump(s, handle, indent=2)
    os.replace(target + ".tmp", target)
    print("structured_output present: wrote", target)
elif os.path.exists(target):
    print("structured_output MISSING: kept the previous", target)
else:
    print("structured_output MISSING: no findings file")
reasons = []
if rc != "0":
    reasons.append("agy exit code %s" % rc)
if d.get("status") != "SUCCESS":
    reasons.append("status is %s" % d.get("status"))
if not isinstance(s, dict):
    reasons.append("no structured_output")
print("RUN FAILED: " + "; ".join(reasons) if reasons else "RUN OK")
sys.exit(1 if reasons else 0)
PY
  if [ "$bad" = 1 ]; then echo "--- stderr log ($LOG) ---"; cat "$LOG"; echo "--- end of log ---"; fi

  changes="$(diff "$SCRATCH/gemini-fp-before.txt" "$SCRATCH/gemini-fp-after.txt")"
  if [ -z "$changes" ]; then echo "repo unchanged"; else echo "REPO CHANGED:"; printf '%s\n' "$changes"; bad=1; fi
  left="$(ls -A "$WS")"
  if [ -z "$left" ]; then echo "workspace empty"; else echo "WORKSPACE NOT EMPTY:"; printf '%s\n' "$left"; bad=1; fi
  exit "$bad"
}

case "$MODE" in
  preflight) preflight ;;
  run|resume) review ;;
  -h|--help) usage ;;
  *) usage >&2; die "the first argument must be preflight, run, or resume" ;;
esac
