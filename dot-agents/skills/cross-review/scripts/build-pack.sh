#!/usr/bin/env bash
# Build the context pack for a code review of the diff since a fixed point.
# Used by the cross-review skill, code-reviewer, and code-reviewer-gemini, so every reviewer sees the same inputs.
# Installed path: ~/.agents/skills/cross-review/scripts/build-pack.sh
#
# Usage: build-pack.sh --repo <dir> --ref <fixed point> --out <pack dir> [--spec <file>]
# Prints the absolute pack path on success. Exits 1 with "build-pack: <reason>" on stderr on failure.
#
# Pack files:
#   diff.patch         git diff --merge-base <ref> (tracked files only; untracked files are NOT in it)
#   untracked.txt      absolute paths of untracked files (read each in full)
#   commits.txt        git log <ref>..HEAD --oneline
#   changed-files.txt  absolute paths of tracked files in the diff that still exist
#   deleted-files.txt  repo-relative paths of files the diff deletes (old content is in diff.patch)
#   meta.txt           repo, ref, merge-base, head
#   symbols.txt        names defined in changed code lines and untracked code files (best effort)
#   callers.txt        rg hits for each symbol, capped (best effort)
#   spec.md            copy of --spec, when given
set -euo pipefail

die() { echo "build-pack: $*" >&2; exit 1; }
usage() { sed -n '6,7p' "$0" | sed 's/^# //'; }

REPO="" REF="" SPEC="" OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --repo|--ref|--spec|--out)
      [ $# -ge 2 ] || die "$1 needs a value"
      case "$1" in
        --repo) REPO="$2" ;; --ref) REF="$2" ;; --spec) SPEC="$2" ;; --out) OUT="$2" ;;
      esac
      shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

[ -n "$REPO" ] || die "--repo is required"
[ -n "$REF" ] || die "--ref is required"
[ -n "$OUT" ] || die "--out is required"
REPO="$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null)" || die "not a git work tree: $REPO"
git -C "$REPO" rev-parse --verify --quiet "$REF^{commit}" >/dev/null || die "ref does not resolve: $REF"
BASE="$(git -C "$REPO" merge-base "$REF" HEAD 2>/dev/null)" || die "no merge-base between $REF and HEAD (unrelated histories or shallow clone)"
HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"
if [ -n "$SPEC" ] && [ ! -f "$SPEC" ]; then die "spec file not found: $SPEC"; fi

# The user's git config must not change the pack: the awk hunk filter below needs plain
# "a/" "b/" headers, and every git diff call passes --no-ext-diff --no-color.
GIT=(git -C "$REPO" -c core.quotePath=false -c diff.noprefix=false -c diff.mnemonicPrefix=false)
# abs_list: NUL-separated repo-relative names on stdin -> one absolute path per line, never quoted.
abs_list() { while IFS= read -r -d '' f; do printf '%s/%s\n' "$REPO" "$f"; done; }
rel_list() { while IFS= read -r -d '' f; do printf '%s\n' "$f"; done; }

# Decide emptiness before writing into --out, so a failed run leaves --out as it was.
DIFF_TMP="$(mktemp)"; CALLERS_TMP=""
trap 'rm -f "$DIFF_TMP" ${CALLERS_TMP:+"$CALLERS_TMP"}' EXIT
"${GIT[@]}" diff --no-ext-diff --no-color --merge-base "$REF" > "$DIFF_TMP"
UNTRACKED="$("${GIT[@]}" ls-files -z --others --exclude-standard | abs_list)"
if [ ! -s "$DIFF_TMP" ] && [ -z "$UNTRACKED" ]; then
  die "empty diff: no tracked changes since $REF and no untracked files"
fi

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd -P)"
[ -z "$(ls -A "$OUT")" ] || die "pack dir is not empty: $OUT"

cat "$DIFF_TMP" > "$OUT/diff.patch"
if [ -n "$UNTRACKED" ]; then printf '%s\n' "$UNTRACKED" > "$OUT/untracked.txt"; else : > "$OUT/untracked.txt"; fi
"${GIT[@]}" log --no-color --oneline "$REF..HEAD" > "$OUT/commits.txt"
"${GIT[@]}" diff --no-ext-diff --no-color --merge-base "$REF" --name-only -z --diff-filter=d | abs_list > "$OUT/changed-files.txt"
"${GIT[@]}" diff --no-ext-diff --no-color --merge-base "$REF" --name-only -z --diff-filter=D | rel_list > "$OUT/deleted-files.txt"
printf 'repo=%s\nref=%s\nbase=%s\nhead=%s\n' "$REPO" "$REF" "$BASE" "$HEAD_SHA" > "$OUT/meta.txt"
if [ -n "$SPEC" ]; then cp "$SPEC" "$OUT/spec.md"; fi

# Symbols: names after a definition keyword, from changed lines and from untracked code files.
# Prose files are skipped: in English text the keywords match plain words, not definitions.
# The diff skips them with git pathspecs, so no file name is parsed out of the diff text.
# The awk drops the file headers: it prints +/- lines only inside a hunk (after "@@").
# Skip names shorter than 4 characters and common words: they match everywhere and drown the callers file.
PROSE_EXT="md markdown mdx txt rst adoc"
PROSE_SPECS=()
for e in $PROSE_EXT; do PROSE_SPECS+=(":(exclude,icase)*.$e"); done
is_prose() {
  local lower e
  lower="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  for e in $PROSE_EXT; do case "$lower" in *."$e") return 0 ;; esac; done
  return 1
}
STOP=" action agent args array config count data default error false file files index input item items key keys line lines list main name names none null number object options output path paths result self string test text this true type types value values "
{
  "${GIT[@]}" diff --no-ext-diff --no-color --merge-base "$REF" -U0 -- . "${PROSE_SPECS[@]}" \
    | awk '/^diff --git / { hunk = 0; next } /^@@/ { hunk = 1; next } hunk && /^[+-]/ { print }'
  while IFS= read -r f; do
    if is_prose "$f"; then continue; fi
    if [ -f "$f" ] && [ "$(wc -c < "$f")" -le 1000000 ]; then grep -I -h '' "$f" || true; fi
  done < "$OUT/untracked.txt"
} | { grep -oE '(def|function|func|fn|class|interface|type|const|let|var) +[A-Za-z_][A-Za-z0-9_]*' || true; } \
  | awk -v stop="$STOP" 'length($2) >= 4 && index(stop, " " tolower($2) " ") == 0 { print $2 }' \
  | sort -u | awk 'NR <= 30' > "$OUT/symbols.txt"

# Callers: at most 20 hits per symbol and 30000 bytes in total. awk reads all input, so no SIGPIPE.
CALLERS_TMP="$(mktemp)"
while IFS= read -r s; do
  echo "## $s"
  if command -v rg >/dev/null 2>&1; then
    rg -n -w --max-count 5 -- "$s" "$REPO" 2>/dev/null | awk 'NR <= 20' || true
  else
    "${GIT[@]}" grep --no-color -n -w -I --untracked --full-name -e "$s" 2>/dev/null | awk -v r="$REPO/" 'NR <= 20 { print r $0 }' || true
  fi
done < "$OUT/symbols.txt" > "$CALLERS_TMP"
if [ "$(wc -c < "$CALLERS_TMP")" -gt 30000 ]; then
  # Drop the line the cut splits, so the note starts on its own line. LC_ALL=C: the cut may split a character.
  head -c 30000 "$CALLERS_TMP" | LC_ALL=C sed '$d' > "$OUT/callers.txt"
  echo "... (callers output cut at 30000 bytes)" >> "$OUT/callers.txt"
else
  cat "$CALLERS_TMP" > "$OUT/callers.txt"
fi

echo "$OUT"
