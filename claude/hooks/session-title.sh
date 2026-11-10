#!/bin/bash
# session-title: name the session on UserPromptSubmit, so a window is not left
# titled "/clear clear" (hookSpecificOutput.sessionTitle has the effect of /rename).
# Rule 1: this session owns a task anchor -> the title is the task text (line 2).
# Rule 2: else the first non-empty line of the first prompt that is no /command.
# Each value is sent once: ~/.claude/session-titles/<session_id> holds the last
# title set, so a later manual /rename is not overwritten on every prompt.
# Never blocks the prompt: every path exits 0, errors print nothing.
input=$(cat)
# Windows (Git Bash): see task-anchor.sh.
case "${OSTYPE:-}" in
  msys*|cygwin*) jq() { MSYS2_ARG_CONV_EXCL='*' command jq -b "$@"; } ;;
esac
input_cwd='' session_id='' prompt=''
eval "$(jq -r 'def nl: if endswith("\n") then .[:-1] | nl else . end;
  def s: (. // "") | if type == "string" then . else tojson end | explode | map(select(. != 0)) | implode | nl;
  @sh "input_cwd=\(.cwd | s) session_id=\(.session_id | s) prompt=\(.prompt | s)"' <<<"$input" 2>/dev/null)"
case "$session_id" in ''|*/*|*\\*|.*) exit 0 ;; esac
state="$HOME/.claude/session-titles/$session_id"

# Anchor dir as task-anchor.sh finds it (same root, same slug).
cwd="${CLAUDE_PROJECT_DIR:-}"
[ -z "$cwd" ] && cwd="$input_cwd"
[ -z "$cwd" ] && cwd="$PWD"
case "${OSTYPE:-}" in
  msys*|cygwin*) case "$cwd" in /*) cwd=$(cygpath -w "$cwd") ;; esac ;;
esac
# shellcheck source-path=SCRIPTDIR source=anchor-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/anchor-lib.sh" 2>/dev/null || exit 0
cwd=$(project_root "$cwd")
# ponytail: slug copied from task-anchor.sh (inline there, no function); move both to anchor-lib if it changes.
case "$cwd" in
  *[![:ascii:]]*) slug=$(printf '%s' "$cwd" | sed 's/[^A-Za-z0-9]/-/g') ;;
  *) slug=${cwd//[!0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz]/-} ;;
esac
anchor_dir="$HOME/.claude/task-anchors/$slug"

raw=
for f in "$anchor_dir"/*.md; do
  is_task_file "$f" || continue
  [ "$(extract_field "$f" owner)" = "$session_id" ] || continue
  { read -r _; read -r raw; } < "$f" 2>/dev/null
  break
done
if [ -z "$raw" ]; then
  case "$prompt" in /*) exit 0 ;; esac
  [ -e "$state" ] && exit 0
  raw=$prompt
fi

# Line 1: the clean title (whitespace collapsed, no newline). Line 2: the JSON.
out=$(jq -nr --arg t "$raw" '$t | split("\n") | map(select(test("\\S")))[0] // ""
  | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "")
  | if length > 60 then .[:60] + "…" else . end
  | select(. != "")
  | ., ({hookSpecificOutput: {hookEventName: "UserPromptSubmit", sessionTitle: .}} | tojson)' 2>/dev/null)
title=${out%%$'\n'*}
json=${out#*$'\n'}
[ -n "$title" ] && [ "$json" != "$out" ] || exit 0
old=
[ -e "$state" ] && IFS= read -r old < "$state" 2>/dev/null
[ "$old" = "$title" ] && exit 0
mkdir -p "${state%/*}" 2>/dev/null
printf '%s' "$title" > "$state" 2>/dev/null
printf '%s\n' "$json"
exit 0
