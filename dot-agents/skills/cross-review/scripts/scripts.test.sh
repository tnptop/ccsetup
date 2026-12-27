#!/bin/bash
# Runnable check for build-pack.sh, spot-check.py, and run-gemini.sh. Usage: bash scripts.test.sh
# Builds throwaway git repos in a temp dir. Never touches the real repo. Never runs the real agy.
# node opencode/agents.test.mjs runs this file too.

DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD="$DIR/build-pack.sh"; SPOT="$DIR/spot-check.py"; RUN="$DIR/run-gemini.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
# The user's git config may sign commits and tags. With tag.gpgsign on, `git tag` asks
# for a message and fails. Turn both off for every git call in this file, the fake agy too.
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=commit.gpgsign GIT_CONFIG_VALUE_0=false \
  GIT_CONFIG_KEY_1=tag.gpgsign GIT_CONFIG_VALUE_1=false

N=0; FAILED=0
t() { # t <note> <command...>: PASS when the command succeeds
  local note="$1"; shift; N=$((N+1))
  if "$@"; then echo "PASS $N $note"; else echo "FAIL $N $note"; FAILED=$((FAILED+1)); fi
}
has() { grep -qxF -- "$2" "$1"; }     # has <file> <exact line>
lacks() { ! grep -qxF -- "$2" "$1"; }
G() { git -C "$R" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false "$@"; }

# --- fixture repo: a space in the repo path, and every kind of change ---
R="$TMP/repo dir"; mkdir -p "$R"
git init -q "$R"
mkdir -p "$R/src" "$R/docs" "$R/with space" "$R/café" "$R/notes dir"
printf 'function oldThing() {}\n' > "$R/src/app.js"
printf 'def removedFunc():\n    return 1\n' > "$R/gone.py"
printf '# Guide\n' > "$R/docs/guide.md"
printf 'A class DeletedProse lives here.\n' > "$R/docs/old.md"
printf 'let x = 1\n' > "$R/with space/a b.js"
printf 'let y = 1\n' > "$R/café/naïve.js"
printf 'Notes\n' > "$R/notes dir/read me.md"
printf 'let keep = 1\n' > "$R/src/keep.js"
printf 'let stage = 1\n' > "$R/src/stage.js"
G add -A; G commit -qm base; G tag base
BASE_SHA="$(G rev-parse base)"
printf 'function oldThing() {}\nfunction addedThing() {}\n' > "$R/src/app.js"
G rm -q "$R/gone.py" "$R/docs/old.md"
printf '# Guide\nA type that is class Prosey.\n' > "$R/docs/guide.md"
printf 'let x = 1\nconst spacedName = 2\n' > "$R/with space/a b.js"
printf 'let y = 1\nfunction cafeFunc() {}\n' > "$R/café/naïve.js"
printf 'Notes\nfunction proseFunc in a doc\n' > "$R/notes dir/read me.md"
G add -A; G commit -qm change
# Uncommitted tracked changes: one unstaged, one staged.
printf 'let keep = 1\nfunction unstagedFunc() {}\n' > "$R/src/keep.js"
printf 'let stage = 1\nfunction stagedFunc() {}\n' > "$R/src/stage.js"; G add "$R/src/stage.js"
printf 'export function untrackedFunc() {}\n' > "$R/new.ts"
printf 'class UntrackedProse\n' > "$R/NEW.MD"
printf 'the spec\n' > "$TMP/spec.txt"

# --- build-pack.sh: a good run ---
OUTPUT="$(bash "$BUILD" --repo "$R" --ref base --out "$TMP/pack" --spec "$TMP/spec.txt" 2>&1)"; RC=$?
P="$TMP/pack"
t "build-pack: exit 0" test "$RC" = 0
t "build-pack: prints the absolute pack path" test "$OUTPUT" = "$(cd "$P" && pwd -P)"
for f in diff.patch untracked.txt commits.txt changed-files.txt deleted-files.txt meta.txt symbols.txt callers.txt spec.md; do
  t "build-pack: writes $f" test -f "$P/$f"
done
RR="$(cd "$R" && pwd -P)"
t "untracked: absolute code file" has "$P/untracked.txt" "$RR/new.ts"
t "untracked: absolute prose file" has "$P/untracked.txt" "$RR/NEW.MD"
t "changed: path with a space, unquoted" has "$P/changed-files.txt" "$RR/with space/a b.js"
t "changed: non-ASCII path, unquoted" has "$P/changed-files.txt" "$RR/café/naïve.js"
t "changed: plain path" has "$P/changed-files.txt" "$RR/src/app.js"
t "changed: no deleted file" lacks "$P/changed-files.txt" "$RR/gone.py"
t "changed: no quote characters" bash -c '! grep -q "\"" "$1"' _ "$P/changed-files.txt"
t "deleted: code file" has "$P/deleted-files.txt" "gone.py"
t "deleted: prose file" has "$P/deleted-files.txt" "docs/old.md"
t "meta: base is the merge-base" has "$P/meta.txt" "base=$BASE_SHA"
t "meta: repo is absolute" has "$P/meta.txt" "repo=$RR"
t "commits: one commit" test "$(wc -l < "$P/commits.txt" | tr -d ' ')" = 1
t "spec: copied" has "$P/spec.md" "the spec"
for s in addedThing spacedName cafeFunc untrackedFunc removedFunc unstagedFunc stagedFunc; do
  t "symbols: has $s" has "$P/symbols.txt" "$s"
done
for s in Prosey proseFunc UntrackedProse DeletedProse that oldThing; do
  t "symbols: skips $s" lacks "$P/symbols.txt" "$s"
done
t "callers: lists a symbol" grep -qx '## addedThing' "$P/callers.txt"
t "callers: lists a hit" has "$P/callers.txt" "$RR/src/app.js:2:function addedThing() {}"
t "diff: has the unstaged change" has "$P/diff.patch" "+function unstagedFunc() {}"
t "diff: has the staged change" has "$P/diff.patch" "+function stagedFunc() {}"

# --- build-pack.sh: git grep fallback when rg is not on PATH ---
NORG="$TMP/bin-no-rg"; mkdir "$NORG"
for tool in git sed mktemp mkdir ls cat cp wc tr grep awk sort head rm; do ln -s "$(command -v "$tool")" "$NORG/$tool"; done
BASH_BIN="$(command -v bash)"
t "no rg: rg is not on the test PATH" env PATH="$NORG" "$BASH_BIN" -c '! command -v rg'
PATH="$NORG" "$BASH_BIN" "$BUILD" --repo "$R" --ref base --out "$TMP/p-norg" > /dev/null 2>&1; RC=$?
t "no rg: exit 0" test "$RC" = 0
t "no rg: git grep finds a tracked caller" has "$TMP/p-norg/callers.txt" "$RR/src/app.js:2:function addedThing() {}"
t "no rg: git grep finds an untracked caller" has "$TMP/p-norg/callers.txt" "$RR/new.ts:1:export function untrackedFunc() {}"
t "no rg: same symbols" cmp -s "$P/symbols.txt" "$TMP/p-norg/symbols.txt"

# --- build-pack.sh: the user's git config does not change the pack ---
printf '#!/bin/sh\necho JUNK-FROM-EXTERNAL-DIFF\n' > "$TMP/junk-diff.sh"; chmod +x "$TMP/junk-diff.sh"
git -C "$R" config color.ui always; git -C "$R" config color.diff always
git -C "$R" config diff.noprefix true; git -C "$R" config diff.mnemonicPrefix true
git -C "$R" config diff.external "$TMP/junk-diff.sh"
bash "$BUILD" --repo "$R" --ref base --out "$TMP/p-hostile" > /dev/null 2>&1; RC=$?
for k in color.ui color.diff diff.noprefix diff.mnemonicPrefix diff.external; do git -C "$R" config --unset "$k"; done
t "hostile config: exit 0" test "$RC" = 0
t "hostile config: diff.patch is the normal diff" cmp -s "$P/diff.patch" "$TMP/p-hostile/diff.patch"
t "hostile config: a/ b/ headers" grep -q '^diff --git a/src/app.js b/src/app.js$' "$TMP/p-hostile/diff.patch"
t "hostile config: symbols still found" cmp -s "$P/symbols.txt" "$TMP/p-hostile/symbols.txt"
t "hostile config: commits.txt has no color" cmp -s "$P/commits.txt" "$TMP/p-hostile/commits.txt"

# --- build-pack.sh: the 30000-byte callers cap ---
B="$TMP/big"; git init -q "$B"
PAD="$(printf '%0100d' 0 | tr 0 x)"
for n in 1 2 3 4; do
  for i in $(seq -w 1 30); do for k in 1 2 3 4 5; do echo "bigSym$i(); // $PAD END"; done; done > "$B/callers$n.js"
done
git -C "$B" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false add -A
git -C "$B" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm base
for i in $(seq -w 1 30); do echo "function bigSym$i() {}"; done > "$B/defs.js"
bash "$BUILD" --repo "$B" --ref HEAD --out "$TMP/p-big" > /dev/null 2>&1; RC=$?
MARK="... (callers output cut at 30000 bytes)"
t "callers cap: exit 0" test "$RC" = 0
t "callers cap: 30 symbols" test "$(wc -l < "$TMP/p-big/symbols.txt" | tr -d ' ')" = 30
t "callers cap: at most 30000 bytes plus the note" test "$(wc -c < "$TMP/p-big/callers.txt")" -le $((30000 + ${#MARK} + 1))
t "callers cap: the note is the last line" test "$(tail -n 1 "$TMP/p-big/callers.txt")" = "$MARK"
t "callers cap: no line cut in half" bash -c '! grep -vE "^## |^\.\.\. \(callers output cut|END\$|\{\}\$" "$1"' _ "$TMP/p-big/callers.txt"

# --- build-pack.sh: errors exit 1 with a reason ---
ERR="$(bash "$BUILD" --repo "$R" --ref no-such-ref --out "$TMP/p-bad" 2>&1)"; RC=$?
t "bad ref: exit 1" test "$RC" = 1
t "bad ref: says why" test "$ERR" = "build-pack: ref does not resolve: no-such-ref"
ERR="$(bash "$BUILD" --repo "$R" --ref base --out "$P" 2>&1)"; RC=$?
t "non-empty --out: exit 1" test "$RC" = 1
t "non-empty --out: says why" grep -q "pack dir is not empty" <<< "$ERR"
ERR="$(bash "$BUILD" --repo "$R" --ref base --out "$TMP/p-x" --spec "$TMP/missing.txt" 2>&1)"; RC=$?
t "missing spec: exit 1" test "$RC" = 1
ERR="$(bash "$BUILD" --repo "$R" --ref base --bogus 2>&1)"; RC=$?
t "unknown argument: exit 1" test "$RC" = 1
C="$TMP/clean"; git init -q "$C"; printf 'a\n' > "$C/a.txt"
git -C "$C" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false add -A
git -C "$C" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm one
ERR="$(bash "$BUILD" --repo "$C" --ref HEAD --out "$TMP/p-empty" 2>&1)"; RC=$?
t "empty diff: exit 1" test "$RC" = 1
t "empty diff: says why" grep -q "empty diff" <<< "$ERR"
t "empty diff: --out is not created" test ! -e "$TMP/p-empty"
mkdir "$TMP/p-empty2"
bash "$BUILD" --repo "$C" --ref HEAD --out "$TMP/p-empty2" > /dev/null 2>&1
t "empty diff: an empty --out stays empty" test -z "$(ls -A "$TMP/p-empty2")"

# --- spot-check.py: hostile and broken findings ---
# A symlink in the repo that points outside it. Made here, after every build-pack run on $R.
printf 'outside 1\noutside 2\n' > "$TMP/outside.js"; ln -s "$TMP/outside.js" "$R/link-out.js"
cat > "$TMP/findings.json" <<'JSON'
{"summary": "s", "checked_fine": [], "not_checked": [], "findings": [
  {"id": "F1", "file": "src/app.js", "line": 2, "tags": null, "evidence_type": "quoted", "problem": "p1", "evidence": "function addedThing() {}"},
  {"id": "F2", "file": "a[$(touch pwned-marker)]", "line": 3, "tags": []},
  {"id": "F3", "file": "src/app.js", "line": 0, "tags": []},
  {"id": "F4", "file": "gone.py", "line": 1, "tags": []},
  {"id": "F5", "file": "gone.py", "line": 99, "tags": []},
  {"id": "F6", "file": "/etc/hosts", "line": 1, "tags": []},
  {"id": "F7", "file": "src/app.js", "line": "2"},
  {"id": "F8", "file": "../outside.js", "line": 1, "tags": ["UNVERIFIED REFERENCE"]},
  {"id": "F9", "file": "link-out.js", "line": 1, "tags": []},
  {"id": "F10", "file": "src/app.js", "line": true, "tags": []},
  {"id": "F11", "file": "docs/old.md", "line": 1, "tags": ["UNVERIFIED REFERENCE"]},
  {"id": "F12", "file": "src/app.js", "line": 1, "tags": ["UNVERIFIED REFERENCE", "Question", "UNVERIFIED REFERENCE"]}
]}
JSON
OUTPUT="$(cd "$TMP" && python3 -I "$SPOT" --findings "$TMP/findings.json" --pack "$P" 2>&1)"; RC=$?
t "spot-check: exit 0" test "$RC" = 0
t "spot-check: the injected command never ran" test ! -e "$TMP/pwned-marker"
line_has() { grep -qF -- "$1" <<< "$OUTPUT"; }
t "F1 in range" line_has "== F1 src/app.js:2 in range"
t "F1 prints the cited line" line_has "     2  function addedThing() {}"
t "F1 prints the evidence" line_has "   evidence: function addedThing() {}"
t "F1 prints evidence_type" line_has "   evidence_type: quoted"
t "F2 injection is a missing file" line_has "== F2 a[\$(touch pwned-marker)]:3 UNVERIFIED REFERENCE (file not found)"
t "F3 line 0" line_has "== F3 src/app.js:0 UNVERIFIED REFERENCE (line out of range, file has 2 lines)"
t "F4 deleted file" line_has "== F4 gone.py:1 deleted file (checked at base)"
t "F4 prints the base line" line_has "     1  def removedFunc():"
t "F5 deleted file, line out of range" line_has "== F5 gone.py:99 UNVERIFIED REFERENCE (line out of range, file has 2 lines)"
t "F6 outside the repo" line_has "== F6 /etc/hosts:1 UNVERIFIED REFERENCE (outside the repo)"
t "F7 line not an integer" line_has "== F7 src/app.js:2 UNVERIFIED REFERENCE (line is not an integer)"
t "F9 symlink to outside the repo" line_has "== F9 link-out.js:1 UNVERIFIED REFERENCE (outside the repo)"
t "F10 boolean line" line_has "== F10 src/app.js:True UNVERIFIED REFERENCE (line is not an integer)"
t "F11 deleted file in a subdirectory" line_has "== F11 docs/old.md:1 deleted file (checked at base)"
t "F11 prints the base line" line_has "     1  A class DeletedProse lives here."
t "F12 stale tag, line now valid" line_has "== F12 src/app.js:1 in range"
t "summary line" line_has "spot-check: 12 checked, 8 unverified, 2 on deleted files"
TAGS="$(python3 -I -c 'import json,sys; print(" ".join("%s=%s" % (f["id"], "|".join(f["tags"])) for f in json.load(open(sys.argv[1]))["findings"]))' "$TMP/findings.json")"
U="UNVERIFIED REFERENCE"
t "tags written back, null becomes [], no duplicate, stale tag cleared" test "$TAGS" = "F1= F2=$U F3=$U F4= F5=$U F6=$U F7=$U F8=$U F9=$U F10=$U F11= F12=Question"
echo 'not json' > "$TMP/bad.json"
python3 -I "$SPOT" --findings "$TMP/bad.json" --pack "$P" > /dev/null 2>&1; RC=$?
t "spot-check: unusable input exits 2" test "$RC" = 2

# --- run-gemini.sh: a fake agy, first on PATH. Files in $FAKE set what it does and record what it got ---
FAKE="$TMP/fake"; FAKEBIN="$TMP/fakebin"; mkdir "$FAKE" "$FAKEBIN"
cat > "$FAKEBIN/agy" <<'SH'
#!/bin/bash
case "${1:-}" in
  --version) echo "9.9.9-fake"; exit 0 ;;
  usage) cat "$FAKE/usage.json"; exit "$(cat "$FAKE/usage-rc")" ;;
esac
printf '%s\n' "$@" > "$FAKE/args"; pwd -P > "$FAKE/cwd"; ls -A > "$FAKE/cwd-listing"
if [ -f "$FAKE/side.sh" ]; then . "$FAKE/side.sh"; fi
cat "$FAKE/out.json"; echo "fake agy stderr line" >&2; exit "$(cat "$FAKE/rc")"
SH
chmod +x "$FAKEBIN/agy"
gem() { PATH="$FAKEBIN:$PATH" FAKE="$FAKE" bash "$RUN" "$@"; }
fake() { # fake <exit code> <stdout> [side effect]: what the next fake agy run does
  echo "$1" > "$FAKE/rc"; printf '%s\n' "$2" > "$FAKE/out.json"
  if [ $# -ge 3 ]; then printf '%s\n' "$3" > "$FAKE/side.sh"; else rm -f "$FAKE/side.sh"; fi
}
usage_json() { # usage_json <status> <remaining fraction of the Gemini 5h bucket>
  printf '{"status": "%s", "command": {"data": {"groups": [{"name": "Gemini Models", "buckets": [{"window": "weekly", "remaining_fraction": 0.9, "reset_time": "2026-12-26T03:28:41Z"}, {"window": "5h", "remaining_fraction": %s, "reset_time": "2026-12-19T19:12:44Z"}]}, {"name": "Claude and GPT models", "buckets": [{"window": "5h", "remaining_fraction": 0}]}]}}}\n' "$1" "$2" > "$FAKE/usage.json"
}
out_has() { grep -qxF -- "$1" <<< "$OUTPUT"; }   # out_has <exact output line>
RO_STRING='{"permissions":{"allow":["read_file(*)"],"deny":["write_file(*)","command(*)"]}}'
GOOD='{"status": "SUCCESS", "conversation_id": "conv-1", "duration_seconds": 12, "usage": {"total_tokens": 34}, "structured_output": {"summary": "first", "checked_fine": [], "not_checked": [], "findings": []}}'

# --- run-gemini.sh preflight ---
usage_json SUCCESS 0.5; echo 0 > "$FAKE/usage-rc"
OUTPUT="$(gem preflight 2>&1)"; RC=$?
S="$(sed -n 's/^SCRATCH=//p' <<< "$OUTPUT")"
t "preflight: exit 0" test "$RC" = 0
t "preflight: makes a scratch dir and prints it" test -d "$S"
t "preflight: the scratch path is absolute" grep -q '^/' <<< "$S"
t "preflight: prints the agy path and version" out_has "agy=$FAKEBIN/agy version=9.9.9-fake"
t "preflight: prints each bucket" out_has "Gemini Models 5h 0.5 2026-12-19T19:12:44Z"
t "preflight: an empty bucket of another group is fine" out_has "PREFLIGHT OK"
t "preflight: keeps the usage output" test -s "$S/gemini-usage.json"
OUTPUT="$(gem preflight --scratch "$TMP/given scratch" 2>&1)"; RC=$?
t "preflight: uses the given scratch dir" out_has "SCRATCH=$TMP/given scratch"
OUTPUT="$(gem preflight --scratch "" 2>&1)"; RC=$?
t "preflight: an empty --scratch makes a new dir" test -d "$(sed -n 's/^SCRATCH=//p' <<< "$OUTPUT")"
usage_json SUCCESS 0
OUTPUT="$(gem preflight --scratch "$S" 2>&1)"; RC=$?
t "preflight, no quota: exit 1" test "$RC" = 1
t "preflight, no quota: names the window and the reset time" out_has "PREFLIGHT FAILED: quota exhausted: Gemini Models, 5h window, resets 2026-12-19T19:12:44Z"
t "preflight, no quota: not OK" bash -c '! grep -q "PREFLIGHT OK" <<< "$1"' _ "$OUTPUT"
usage_json ERROR 0.5
OUTPUT="$(gem preflight --scratch "$S" 2>&1)"; RC=$?
t "preflight, bad status: exit 1" test "$RC" = 1
t "preflight, bad status: says why" out_has "PREFLIGHT FAILED: agy usage status is ERROR"
usage_json SUCCESS 0.5; echo 7 > "$FAKE/usage-rc"
OUTPUT="$(gem preflight --scratch "$S" 2>&1)"; RC=$?
t "preflight, usage fails: exit 1" test "$RC" = 1
t "preflight, usage fails: says why" out_has "PREFLIGHT FAILED: agy usage exit code 7"
echo 'not json' > "$FAKE/usage.json"; echo 0 > "$FAKE/usage-rc"
OUTPUT="$(gem preflight --scratch "$S" 2>&1)"; RC=$?
t "preflight, usage is not JSON: exit 1" test "$RC" = 1
t "preflight, usage is not JSON: prints the output" out_has "not json"
OUTPUT="$(PATH="$NORG" HOME="$TMP/no-home" "$BASH_BIN" "$RUN" preflight --scratch "$S" 2>&1)"; RC=$?
t "preflight, no agy: exit 1" test "$RC" = 1
t "preflight, no agy: says why" out_has "PREFLIGHT FAILED: agy binary not found: $TMP/no-home/.local/bin/agy"
echo 'a file' > "$TMP/not-a-dir"
OUTPUT="$(gem preflight --scratch "$TMP/not-a-dir/sub" 2>&1)"; RC=$?
t "preflight, scratch dir cannot be made: exit 1" test "$RC" = 1
t "preflight, scratch dir cannot be made: says why" out_has "PREFLIGHT FAILED: cannot make the scratch dir: $TMP/not-a-dir/sub"
printf '{"status": "SUCCESS", "command": {"data": {"groups": [{"name": "Gemini Models", "buckets": [{"window": "5h", "remaining_fraction": 0.5}]}, {"name": "Gemini Flash Lite", "buckets": [{"window": "5h", "remaining_fraction": 0}]}]}}}\n' > "$FAKE/usage.json"
OUTPUT="$(gem preflight --scratch "$S" 2>&1)"; RC=$?
t "preflight: an empty bucket of another Gemini group is fine" out_has "PREFLIGHT OK"
printf '{"status": "SUCCESS", "command": {"data": {"groups": [{"name": "Gemini Models", "buckets": [{"window": "5h", "remaining_fraction": "0"}]}]}}}\n' > "$FAKE/usage.json"
OUTPUT="$(gem preflight --scratch "$S" 2>&1)"; RC=$?
t "preflight, quota is not a number: exit 1" test "$RC" = 1
t "preflight, quota is not a number: says why" grep -q "^PREFLIGHT FAILED: agy usage output not understood: remaining_fraction '0' in the 5h window" <<< "$OUTPUT"
printf '{"status": "SUCCESS", "command": {"data": {"groups": [{"name": "Claude and GPT models", "buckets": [{"window": "5h", "remaining_fraction": 1}]}]}}}\n' > "$FAKE/usage.json"
OUTPUT="$(gem preflight --scratch "$S" 2>&1)"; RC=$?
t "preflight, no Gemini Models group: says the quota was not checked" out_has "quota not checked: no Gemini Models group in agy usage"
t "preflight, no Gemini Models group: still OK" out_has "PREFLIGHT OK"
usage_json SUCCESS 0.5

# --- run-gemini.sh run: a good run. The repo has a modified file and an untracked file already ---
GR="$TMP/gemini repo"; git init -q "$GR"
GG() { git -C "$GR" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false "$@"; }
printf 'one\n' > "$GR/tracked.txt"; printf 'two\n' > "$GR/other.txt"; printf 'three\n' > "$GR/third.txt"
GG add -A; GG commit -qm base
printf 'one\nedited\n' > "$GR/tracked.txt"; printf 'new\n' > "$GR/untracked.txt"
export GR
printf -- '- a prompt that starts with a dash\n' > "$S/gemini-prompt.md"
fake 0 "$GOOD"
OUTPUT="$(cd "$GR" && gem run --scratch "$S" --repo "$GR" 2>&1)"; RC=$?
WS1="$(sed -n 's/^WS=//p' <<< "$OUTPUT")"
t "run: exit 0" test "$RC" = 0
t "run: RUN OK" out_has "RUN OK"
t "run: repo unchanged" out_has "repo unchanged"
t "run: workspace empty" out_has "workspace empty"
t "run: prints the agy exit code" out_has "exit=0"
t "run: prints the status" out_has "status=SUCCESS"
t "run: prints the conversation id" out_has "conversation_id=conv-1"
t "run: prints the duration" out_has "duration_seconds=12"
t "run: prints the tokens" out_has 'usage={"total_tokens": 34}'
t "run: denied actions default" out_has 'denied_actions="not reported"'
t "run: prints the agy path, version, and model" out_has "agy=$FAKEBIN/agy version=9.9.9-fake model=gemini-4-neon-high"
t "run: writes the findings" test "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["summary"])' "$S/gemini-findings.json")" = first
t "run: the workspace is $S/agy-ws-*" bash -c 'case "$1" in "$2"/agy-ws-*) true ;; *) false ;; esac' _ "$WS1" "$S"
t "run: agy ran in the workspace" test "$(cat "$FAKE/cwd")" = "$(cd "$WS1" && pwd -P)"
t "run: the workspace was empty" test ! -s "$FAKE/cwd-listing"
t "run: passes --settings" has "$FAKE/args" "--settings"
t "run: passes the read-only string" has "$FAKE/args" "$RO_STRING"
t "run: passes the model" has "$FAKE/args" "gemini-4-neon-high"
t "run: passes the print timeout" has "$FAKE/args" "570s"
t "run: passes the schema path" has "$FAKE/args" "$S/gemini-schema.json"
t "run: passes the prompt with --print=" has "$FAKE/args" "--print=- a prompt that starts with a dash"
t "run: no --conversation" lacks "$FAKE/args" "--conversation"
t "run: no forbidden flag" bash -c '! grep -qE -- "^--(sandbox|mode|dangerously-skip-permissions|add-dir)(=|\$)" "$1"' _ "$FAKE/args"
t "run: the schema is JSON and a line starts at 1" test "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["properties"]["findings"]["items"]["properties"]["line"]["minimum"])' "$S/gemini-schema.json")" = 1

# --- run-gemini.sh run: each kind of repo change shows. No cleanup: each run compares before with after ---
fake 0 "$GOOD" 'echo more >> "$GR/tracked.txt"'
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"; RC=$?
t "edit of an already modified file: REPO CHANGED" out_has "REPO CHANGED:"
t "edit of an already modified file: exit 1" test "$RC" = 1
t "edit of an already modified file: the run itself is OK" out_has "RUN OK"
fake 0 "$GOOD" 'echo more >> "$GR/untracked.txt"'
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"
t "edit of an already untracked file: REPO CHANGED" out_has "REPO CHANGED:"
fake 0 "$GOOD" 'echo x > "$GR/created.txt"'
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"
t "new file: REPO CHANGED" out_has "REPO CHANGED:"
fake 0 "$GOOD" 'rm "$GR/third.txt"'
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"
t "deleted file: REPO CHANGED" out_has "REPO CHANGED:"
fake 0 "$GOOD" 'git -C "$GR" branch made-by-agy'
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"
t "new branch: REPO CHANGED" out_has "REPO CHANGED:"
fake 0 "$GOOD" 'git -C "$GR" checkout -q --detach'
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"
t "HEAD leaves its branch: REPO CHANGED" out_has "REPO CHANGED:"
rm "$GR/other.txt"
fake 0 "$GOOD"
OUTPUT="$(gem run --scratch "$S" --repo "$GR/.git/.." 2>&1)"; RC=$?
t "detached HEAD and a deleted file: repo unchanged" out_has "repo unchanged"
t "detached HEAD and a deleted file: exit 0" test "$RC" = 0
fake 0 "$GOOD" 'git -C "$GR" -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m by-agy'
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"
t "new commit on a detached HEAD: REPO CHANGED" out_has "REPO CHANGED:"
fake 0 "$GOOD" 'echo x > left-behind.txt'
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"; RC=$?
t "file left in the workspace: WORKSPACE NOT EMPTY" out_has "WORKSPACE NOT EMPTY:"
t "file left in the workspace: lists it" out_has "left-behind.txt"
t "file left in the workspace: exit 1" test "$RC" = 1
t "file left in the workspace: repo unchanged" out_has "repo unchanged"

# --- run-gemini.sh run: a failed run keeps the last good report ---
fake 1 '{"status": "ERROR", "error": "RESOURCE_EXHAUSTED"}'
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"; RC=$?
t "failed run: exit 1" test "$RC" = 1
t "failed run: says why" out_has "RUN FAILED: agy exit code 1; status is ERROR; no structured_output"
t "failed run: prints the error field" out_has "error=RESOURCE_EXHAUSTED"
t "failed run: prints the stderr log" out_has "fake agy stderr line"
t "failed run: keeps the previous findings" out_has "structured_output MISSING: kept the previous $S/gemini-findings.json"
t "failed run: the findings file is the old one" test "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["summary"])' "$S/gemini-findings.json")" = first
t "failed run: not OK" bash -c '! grep -qx "RUN OK" <<< "$1"' _ "$OUTPUT"
fake 0 '{"status": "ERROR", "structured_output": {"summary": "x"}}'
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"; RC=$?
t "status is not SUCCESS: RUN FAILED" out_has "RUN FAILED: status is ERROR"
t "status is not SUCCESS: exit 1" test "$RC" = 1
fake 3 "$GOOD"
OUTPUT="$(gem run --scratch "$S" --repo "$GR" 2>&1)"; RC=$?
t "agy exit code is not 0: RUN FAILED" out_has "RUN FAILED: agy exit code 3"
t "agy exit code is not 0: exit 1" test "$RC" = 1
S2="$TMP/scratch2"; mkdir "$S2"; echo prompt > "$S2/gemini-prompt.md"
fake 0 '{"status": "SUCCESS", "conversation_id": "conv-2"}'
OUTPUT="$(gem run --scratch "$S2" --repo "$GR" 2>&1)"; RC=$?
t "no structured_output: RUN FAILED" out_has "RUN FAILED: no structured_output"
t "no structured_output: no findings file" out_has "structured_output MISSING: no findings file"
t "no structured_output: nothing written" test ! -e "$S2/gemini-findings.json"
fake 0 'not json'
OUTPUT="$(gem run --scratch "$S2" --repo "$GR" 2>&1)"; RC=$?
t "output is not JSON: RUN FAILED" grep -q '^RUN FAILED: ' <<< "$OUTPUT"
t "output is not JSON: says so" grep -q '^error=agy output is not JSON' <<< "$OUTPUT"

S4="$TMP/scratch4"; mkdir "$S4"; echo prompt > "$S4/gemini-prompt.md"
OUTPUT="$(PATH="$NORG" HOME="$TMP/no-home" "$BASH_BIN" "$RUN" run --scratch "$S4" --repo "$GR" 2>&1)"; RC=$?
t "run, no agy: exit 1" test "$RC" = 1
t "run, no agy: RUN FAILED, not a wrong call" out_has "RUN FAILED: agy binary not found: $TMP/no-home/.local/bin/agy"
t "run, no agy: no workspace made" bash -c '! ls -d "$1"/agy-ws-* > /dev/null 2>&1' _ "$S4"
S3="$TMP/scratch3"; mkdir "$S3"; echo prompt > "$S3/gemini-prompt.md"; chmod a-w "$S3"
OUTPUT="$(gem run --scratch "$S3" --repo "$GR" 2>&1)"; RC=$?
chmod u+w "$S3"
t "run, workspace cannot be made: exit 1" test "$RC" = 1
t "run, workspace cannot be made: RUN FAILED" out_has "RUN FAILED: cannot make the workspace in $S3"

# --- run-gemini.sh resume ---
# resume writes gemini-followup-findings.json. gemini-findings.json keeps the full report of the run.
summary_of() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["summary"])' "$1"; }
printf 'the follow-up question\n' > "$S/gemini-followup.md"
fake 1 '{"status": "ERROR", "error": "timeout"}'
OUTPUT="$(gem resume --scratch "$S" --repo "$GR" --ws "$WS1" --conversation conv-1 2>&1)"; RC=$?
t "first resume fails: exit 1" test "$RC" = 1
t "first resume fails: RUN FAILED" grep -q '^RUN FAILED: ' <<< "$OUTPUT"
t "first resume fails: no follow-up file" out_has "structured_output MISSING: no findings file"
t "first resume fails: no follow-up file written" test ! -e "$S/gemini-followup-findings.json"
t "first resume fails: the report of the run is unchanged" test "$(summary_of "$S/gemini-findings.json")" = first
fake 0 '{"status": "SUCCESS", "conversation_id": "conv-1", "structured_output": {"summary": "second", "checked_fine": [], "not_checked": [], "findings": []}}'
OUTPUT="$(gem resume --scratch "$S" --repo "$GR" --ws "$WS1" --conversation conv-1 2>&1)"; RC=$?
t "resume: exit 0" test "$RC" = 0
t "resume: RUN OK" out_has "RUN OK"
t "resume: repo unchanged" out_has "repo unchanged"
t "resume: passes --conversation" has "$FAKE/args" "--conversation"
t "resume: passes the conversation id" has "$FAKE/args" "conv-1"
t "resume: passes --settings again" has "$FAKE/args" "--settings"
t "resume: passes the read-only string again" has "$FAKE/args" "$RO_STRING"
t "resume: passes the print timeout" has "$FAKE/args" "570s"
t "resume: passes the schema path" has "$FAKE/args" "$S/gemini-schema.json"
t "resume: passes the follow-up with --print=" has "$FAKE/args" "--print=the follow-up question"
t "resume: no forbidden flag" bash -c '! grep -qE -- "^--(sandbox|mode|dangerously-skip-permissions|add-dir)(=|\$)" "$1"' _ "$FAKE/args"
t "resume: agy ran in the workspace of the run" test "$(cat "$FAKE/cwd")" = "$(cd "$WS1" && pwd -P)"
t "resume: says it wrote the follow-up file" out_has "structured_output present: wrote $S/gemini-followup-findings.json"
t "resume: writes the follow-up file" test "$(summary_of "$S/gemini-followup-findings.json")" = second
t "resume: leaves the report of the run unchanged" test "$(summary_of "$S/gemini-findings.json")" = first
fake 1 '{"status": "ERROR", "error": "timeout"}'
OUTPUT="$(gem resume --scratch "$S" --repo "$GR" --ws "$WS1" --conversation conv-1 2>&1)"; RC=$?
t "failed resume: exit 1" test "$RC" = 1
t "failed resume: RUN FAILED" grep -q '^RUN FAILED: ' <<< "$OUTPUT"
t "failed resume: keeps the previous follow-up file" out_has "structured_output MISSING: kept the previous $S/gemini-followup-findings.json"
t "failed resume: the follow-up file is the old one" test "$(summary_of "$S/gemini-followup-findings.json")" = second
t "failed resume: the report of the run is unchanged" test "$(summary_of "$S/gemini-findings.json")" = first
fake 0 "$GOOD" 'git -C "$GR" tag made-by-resume'
OUTPUT="$(gem resume --scratch "$S" --repo "$GR" --ws "$WS1" --conversation conv-1 2>&1)"; RC=$?
t "resume, new tag: REPO CHANGED" out_has "REPO CHANGED:"

# --- run-gemini.sh: a wrong call exits 2 before agy runs ---
rm "$FAKE/args"
wrong() { ERR="$(gem "$@" 2>&1)"; RC=$?; test "$RC" = 2 && grep -q '^run-gemini: ' <<< "$ERR"; }
t "wrong call: no mode" wrong
t "wrong call: unknown mode" wrong review --scratch "$S" --repo "$GR"
t "wrong call: unknown argument" wrong run --scratch "$S" --repo "$GR" --bogus x
t "wrong call: run without --repo" wrong run --scratch "$S"
t "wrong call: run without a scratch dir" wrong run --scratch "$TMP/no-such-dir" --repo "$GR"
t "wrong call: the missing scratch dir is not made" test ! -e "$TMP/no-such-dir"
t "wrong call: run outside a git repo" wrong run --scratch "$S" --repo "$TMP"
t "wrong call: run without a prompt file" wrong run --scratch "$TMP/given scratch" --repo "$GR"
t "wrong call: run with --conversation" wrong run --scratch "$S" --repo "$GR" --conversation conv-1
t "wrong call: resume without --conversation" wrong resume --scratch "$S" --repo "$GR" --ws "$WS1"
t "wrong call: resume without --ws" wrong resume --scratch "$S" --repo "$GR" --conversation conv-1
t "wrong call: resume without a follow-up file" wrong resume --scratch "$S2" --repo "$GR" --ws "$WS1" --conversation conv-1
t "wrong call: agy never ran" test ! -e "$FAKE/args"

echo "$N checks, $FAILED failed"
[ "$FAILED" = 0 ]
