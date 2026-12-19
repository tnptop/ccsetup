#!/bin/bash
# Runnable check for build-pack.sh and spot-check.py. Usage: bash scripts.test.sh
# Builds a throwaway git repo in a temp dir. Never touches the real repo.
# node opencode/agents.test.mjs runs this file too.

DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD="$DIR/build-pack.sh"; SPOT="$DIR/spot-check.py"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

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

echo "$N checks, $FAILED failed"
[ "$FAILED" = 0 ]
