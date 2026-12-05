#!/bin/bash
# Runnable check for the skill prune in install.sh. Usage: bash install.test.sh
# Builds a throwaway HOME and a fixture repo (a copy of install.sh plus a skill lock).
# Never touches the real $HOME. INSTALL_SH=<path> tests another copy of the script.

INSTALL_SH="${INSTALL_SH:-$(cd "$(dirname "$0")" && pwd)/install.sh}"
TMP=$(mktemp -d)
trap 'rm -r "$TMP"' EXIT

# Fixture repo: the lock lists only keep; dot-agents/skills has keep and vendored.
FX="$TMP/repo"
mkdir -p "$FX/dot-agents/skills/keep" "$FX/dot-agents/skills/vendored"
cp "$INSTALL_SH" "$FX/install.sh"
echo '{"version":3,"skills":{"keep":{}}}' > "$FX/dot-agents/.skill-lock.json"

# mkhome <dir>: home lock lists keep, gone, vendored; homeonly is not in the lock.
mkhome() {
  local h="$1" n
  mkdir -p "$h/.agents/skills" "$h/.claude/skills/homeonly-dir"
  echo '{"version":3,"skills":{"keep":{},"gone":{},"vendored":{}}}' > "$h/.agents/.skill-lock.json"
  for n in keep gone homeonly vendored; do
    mkdir -p "$h/.agents/skills/$n"; echo "$n" > "$h/.agents/skills/$n/SKILL.md"
  done
  for n in keep gone vendored; do ln -s "../../.agents/skills/$n" "$h/.claude/skills/$n"; done
}
# snap <dir>: every path under it, with link targets, so two snaps compare the whole tree
snap() { (cd "$1" && find . -print | sort | while IFS= read -r p; do
  if [ -L "$p" ]; then echo "$p -> $(readlink "$p")"; else echo "$p"; fi; done); }
# prune <home> <dry>: source the fixture copy with HOME=<home> and run prune_skills
prune() { (export HOME="$1"; local dry="$2"; set --; source "$FX/install.sh"; set +e; DRY="$dry"; prune_skills); }

N=0; FAILED=0
t() { # t <note> <command...>: PASS when the command succeeds
  local note="$1"; shift; N=$((N+1))
  if "$@"; then echo "PASS $N $note"; else echo "FAIL $N $note"; FAILED=$((FAILED+1)); fi
}

# --- install: gone moves into the backup, its link goes, the rest stays ---
H="$TMP/home-install"; mkhome "$H"
OUT=$(prune "$H" 0 2>&1)
BAK=$(find "$H/.claude/backups" -type d -path '*/.agents/skills-removed/gone' 2>/dev/null)
t "gone folder left ~/.agents/skills" test ! -e "$H/.agents/skills/gone"
t "gone folder is in the backup, content kept" test -f "$BAK/SKILL.md"
t "gone link removed" test ! -L "$H/.claude/skills/gone"
t "keep folder and link untouched" test -f "$H/.agents/skills/keep/SKILL.md" -a -L "$H/.claude/skills/keep"
t "homeonly folder untouched" test -f "$H/.agents/skills/homeonly/SKILL.md"
t "homeonly-dir (real dir) untouched" test -d "$H/.claude/skills/homeonly-dir" -a ! -L "$H/.claude/skills/homeonly-dir"
t "vendored (folder in repo, no lock key) untouched" test -L "$H/.claude/skills/vendored" -a -d "$H/.agents/skills/vendored"
t "log names the prune" grep -q "prune $H/.agents/skills/gone" <<< "$OUT"
t "log names the unlink" grep -q "unlink $H/.claude/skills/gone" <<< "$OUT"

# --- a link that points elsewhere is not ours: keep it ---
H="$TMP/home-foreign"; mkhome "$H"
rm "$H/.claude/skills/gone"; ln -s /somewhere/else "$H/.claude/skills/gone"
prune "$H" 0 >/dev/null 2>&1
t "foreign gone link kept" test -L "$H/.claude/skills/gone"

# --- --dry-run: nothing changes ---
H="$TMP/home-dry"; mkhome "$H"
BEFORE=$(snap "$H")
OUT=$(prune "$H" 1 2>&1)
t "dry run changes nothing" test "$BEFORE" = "$(snap "$H")"
t "dry run prints the planned mv" grep -q "dry: mv $H/.agents/skills/gone" <<< "$OUT"

# --- missing or unreadable home lock: skip silently ---
H="$TMP/home-nolock"; mkhome "$H"; rm "$H/.agents/.skill-lock.json"
BEFORE=$(snap "$H"); OUT=$(prune "$H" 0 2>&1)
t "no home lock: nothing changes, no output" test "$BEFORE" = "$(snap "$H")" -a -z "$OUT"
H="$TMP/home-badlock"; mkhome "$H"; echo 'not json' > "$H/.agents/.skill-lock.json"
BEFORE=$(snap "$H"); OUT=$(prune "$H" 0 2>&1)
t "bad home lock: nothing changes, no output" test "$BEFORE" = "$(snap "$H")" -a -z "$OUT"

# --- --check: one PRUNE line, for gone only ---
H="$TMP/home-check"; mkhome "$H"
OUT=$(HOME="$H" bash "$FX/install.sh" --check 2>&1)
t "--check prints PRUNE for gone" grep -qx "  PRUNE   $H/.agents/skills/gone (dropped from the repo lock)" <<< "$OUT"
t "--check prints exactly one PRUNE line" test "$(grep -c PRUNE <<< "$OUT")" = 1

# --- rollback: prune, then --rollback puts gone back at ~/.agents/skills ---
# rollback <home> [--dry-run]: run the fixture copy on the run's backup dir
rollback() { local d; d=$(find "$1/.claude/backups" -maxdepth 1 -name 'ccsetup-*' | head -1)
  HOME="$1" bash "$FX/install.sh" --rollback "$d" ${2:-} 2>&1; }
H="$TMP/home-rollback"; mkhome "$H"; prune "$H" 0 >/dev/null 2>&1
BEFORE=$(snap "$H"); rollback "$H" --dry-run >/dev/null
t "dry-run rollback changes nothing" test "$BEFORE" = "$(snap "$H")"
OUT=$(rollback "$H")
t "rollback restores the gone folder" test -f "$H/.agents/skills/gone/SKILL.md"
t "rollback restores the gone link" test "$(readlink "$H/.claude/skills/gone")" = "../../.agents/skills/gone"
t "rollback creates no ~/.agents/skills-removed" test ! -e "$H/.agents/skills-removed"
t "rollback leaves keep untouched" test -L "$H/.claude/skills/keep" -a -f "$H/.agents/skills/keep/SKILL.md"

# --- rollback: an existing ~/.agents/skills/gone is kept and logged ---
H="$TMP/home-rollback-exists"; mkhome "$H"; prune "$H" 0 >/dev/null 2>&1
mkdir -p "$H/.agents/skills/gone"; echo new > "$H/.agents/skills/gone/SKILL.md"
OUT=$(rollback "$H")
t "existing target kept" test "$(cat "$H/.agents/skills/gone/SKILL.md")" = new
t "existing target logged as skip" grep -q "skip $H/.agents/skills/gone" <<< "$OUT"
t "skipped skill stays in the backup" test -n "$(find "$H/.claude/backups" -path '*/skills-removed/gone/SKILL.md')"
t "skip creates no ~/.agents/skills-removed" test ! -e "$H/.agents/skills-removed"

echo "$N checks, $FAILED failed"
[ "$FAILED" = 0 ]
