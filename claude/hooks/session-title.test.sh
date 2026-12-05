#!/bin/bash
# Runnable check for session-title.sh. Usage: bash claude/hooks/session-title.test.sh
# Uses a temp HOME and a temp project dir; never touches the real ~/.claude.

HOOK="$(cd "$(dirname "$0")" && pwd)/session-title.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
unset CLAUDE_PROJECT_DIR
FAILED=0
H="$TMP/home"; PROJ="$TMP/proj"
mkdir -p "$H" "$PROJ"
ANCHORS="$H/.claude/task-anchors/$(printf '%s' "$PROJ" | sed 's/[^A-Za-z0-9]/-/g')"

json() { jq -nc --arg s "${2:-sess-1}" --arg p "$1" --arg c "$PROJ" '{session_id:$s,prompt:$p,cwd:$c}'; }

# check <n> <input> <want title, or "" for no output>
check() {
  local n=$1 in=$2 want=$3 out code got
  out=$(printf '%s' "$in" | env HOME="$H" bash "$HOOK" 2>&1); code=$?
  if [ "$code" != 0 ]; then echo "FAIL $n: exit $code, want 0"; FAILED=1; return; fi
  if [ -z "$want" ]; then
    [ -z "$out" ] || { echo "FAIL $n: want no output, got: $out"; FAILED=1; return; }
  else
    got=$(jq -r 'select(.hookSpecificOutput.hookEventName == "UserPromptSubmit") | .hookSpecificOutput.sessionTitle' <<<"$out" 2>/dev/null)
    [ "$got" = "$want" ] || { echo "FAIL $n: title '$got', want '$want' (output: $out)"; FAILED=1; return; }
  fi
  echo "PASS $n"
}

# Rule 2: first plain prompt sets the title (first non-empty line, whitespace collapsed).
check 1 "$(json $'\n  Fix   the\tlogin bug  \nmore detail')" "Fix the login bug"
check 2 "$(json 'Another prompt')" ""
check 3 "$(json '/clear' sess-2)" ""
check 4 "$(json '/claim-task foo')" ""

# Long prompt: cut to 60 chars plus an ellipsis.
LONG=$(printf 'word%.0s ' $(seq 30))
check 5 "$(json "$LONG" sess-3)" "$(printf '%s' "$LONG" | cut -c1-60)…"

# Rule 1: an owned anchor wins, even after rule 2 fired; sent once.
mkdir -p "$ANCHORS"
printf 'STATE 2026-11-10 | ACTIVE | next: x\nShip the   session title hook\nowner: sess-1\n' > "$ANCHORS/title-hook.md"
printf '# index\nnot a task\nowner: sess-1\n' > "$ANCHORS/INDEX.md"
check 6 "$(json 'next prompt')" "Ship the session title hook"
check 7 "$(json 'and another')" ""
check 8 "$(json '/compact')" ""
# Another session's task is not ours: sess-4 falls back to rule 2.
check 9 "$(json 'Plain start' sess-4)" "Plain start"

# Invalid JSON and empty input: exit 0, no output.
check 10 'not json {' ""
check 11 '' ""

exit $FAILED
