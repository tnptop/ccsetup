#!/usr/bin/env bash
# ccsetup: copies Claude Code config between this repo and $HOME.
# Files in $HOME stay real files. Nothing in $HOME points at this repo.
# This repo is the shared setup standard; $HOME holds a plain copy that
# may deviate per machine until you promote a chosen change back here.
#
# Usage:
#   ./install.sh                   copy repo -> $HOME (backs up files it overwrites)
#   ./install.sh sync              copy $HOME -> repo, everything at once (run before you commit; on a machine/<user> branch settings.json syncs unchanged)
#   ./install.sh promote <path>... copy only these paths $HOME -> repo (new files ok)
#   ./install.sh --check           list files that differ between repo and $HOME
#   ./install.sh --dry-run         with install, sync, or promote: print, touch nothing
#   ./install.sh opencode          copy only the OpenCode config, agents, commands, rules and plugins repo -> $HOME
#                                  (on macOS also the MCP reconnect watcher, and (re)loads its LaunchAgent)
#   ./install.sh rules             copy only the shared rules and CLAUDE.md repo -> $HOME
#   ./install.sh plugins           add marketplaces and install plugins via `claude`
#   ./install.sh --rollback [d]    restore a backup dir (default: the newest one)
#
# Paths derive from $HOME, so the same script works for any username.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE="$HOME/.claude"
AGENTS="$HOME/.agents"
OPENCODE="$HOME/.config/opencode"
LOCAL_BIN="$HOME/.local/bin"
GEMINI_DIR="$HOME/.gemini"   # Antigravity CLI (agy) reads its global rules from here
GHOSTTY_CONFIG="$HOME/Library/Application Support/com.mitchellh.ghostty/config.ghostty"
GHOSTTY_THEME="$HOME/.config/ghostty/themes/opencode"
BACKUP_ROOT="$CLAUDE/backups"
BACKUP="$BACKUP_ROOT/ccsetup-$(date +%Y%m%d-%H%M%S)"
# Mods: .claude-plugin/types and tsconfig.json are generated per machine.
EXCLUDES=(--exclude .DS_Store --exclude '*.bak' --exclude .claude-plugin/types --exclude tsconfig.json)

# Skills present in dot-agents/skills that get NO ~/.claude/skills entry.
SKIP_SKILLS="critique-plan-implementation microsoft-foundry"

DRY=0; MODE="install"; ROLLBACK_DIR=""; PROMOTE_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)  DRY=1 ;;
    --check)    MODE="check" ;;
    sync)       MODE="sync" ;;
    plugins)    MODE="plugins" ;;
    opencode)   MODE="opencode" ;;
    rules)      MODE="rules" ;;
    promote)    MODE="promote"; break ;;   # everything after "promote" is paths, handled below
    --rollback) MODE="rollback"
                if [ $# -gt 1 ] && [ "${2#-}" = "$2" ]; then ROLLBACK_DIR="$2"; shift; fi ;;
    -h|--help)  sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done
if [ "$MODE" = "promote" ]; then
  shift   # drop the "promote" token itself
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) DRY=1 ;;
      *)         PROMOTE_ARGS+=("$1") ;;
    esac
    shift
  done
fi

log() { printf '%s\n' "$*"; }
run() { if [ "$DRY" = 1 ]; then log "  dry: $*"; else "$@"; fi; }

# The OpenCode files. opencode.json is merged by key, not copied (see install_opencode_config).
opencode_pairs() {
  echo "opencode/opencode.json|$OPENCODE/opencode.json"
  echo "opencode/plugins/ccsetup-guardrails.js|$OPENCODE/plugins/ccsetup-guardrails.js"
  echo "claude/hooks/block-dangerous-git.sh|$OPENCODE/guardrails/block-dangerous-git.sh"
  echo "claude/hooks/push-gate.sh|$OPENCODE/guardrails/push-gate.sh"
  echo "claude/hooks/token-limit.sh|$OPENCODE/guardrails/token-limit.sh"
  echo "opencode/plugins/verbosity-toggle|$OPENCODE/plugins/verbosity-toggle"
  echo "opencode/plugins/ccsetup-anchor|$OPENCODE/plugins/ccsetup-anchor"
  echo "opencode/agents|$OPENCODE/agents"
  echo "opencode/commands|$OPENCODE/commands"
  echo "shared/AGENTS.md|$OPENCODE/AGENTS.md"
  launchd_pairs
}

# macOS only: the watcher that reconnects opencode MCP servers stuck in "failed"
# after sleep (opencode/mcp-reconnect/mcp-reconnect.sh says why), and its LaunchAgent.
LAUNCH_LABEL="com.ccsetup.opencode-mcp-reconnect"
LAUNCH_PLIST="$HOME/Library/LaunchAgents/$LAUNCH_LABEL.plist"
LAUNCH_STATUS="$HOME/Library/Logs/ccsetup/opencode-mcp-reconnect.status"
LAUNCHCTL="${LAUNCHCTL:-launchctl}"
LAUNCH_CHANGED=0
is_macos() { [ "${CCSETUP_OS:-$(uname -s)}" = Darwin ]; }
launchd_pairs() {
  is_macos || return 0
  echo "opencode/mcp-reconnect/mcp-reconnect.sh|$OPENCODE/mcp-reconnect/mcp-reconnect.sh"
  echo "opencode/mcp-reconnect/$LAUNCH_LABEL.plist|$LAUNCH_PLIST"
}
launch_agent_loaded() { "$LAUNCHCTL" print "gui/$(id -u)/$LAUNCH_LABEL" >/dev/null 2>&1; }
# Run before the copy loop: remember whether the plist is about to change.
note_launch_agent() {
  LAUNCH_CHANGED=0
  if is_macos && ! same "$REPO/opencode/mcp-reconnect/$LAUNCH_LABEL.plist" "$LAUNCH_PLIST"; then LAUNCH_CHANGED=1; fi
}
# Run after the copy loop. A changed script needs no reload: launchd starts it fresh each run.
load_launch_agent() {
  is_macos || return 0
  local domain i
  domain="gui/$(id -u)"
  if launch_agent_loaded; then
    if [ "$LAUNCH_CHANGED" = 0 ]; then log "  ok   launchd $LAUNCH_LABEL (loaded)"; return 0; fi
    log "  reload launchd $LAUNCH_LABEL"
    run "$LAUNCHCTL" bootout "$domain/$LAUNCH_LABEL" || true
    if [ "$DRY" = 0 ]; then   # bootout returns before the job is gone
      for i in 1 2 3 4 5 6 7 8 9 10; do launch_agent_loaded || break; sleep 0.5; done
    fi
  else
    log "  load launchd $LAUNCH_LABEL"
  fi
  if ! run "$LAUNCHCTL" bootstrap "$domain" "$LAUNCH_PLIST"; then
    log "  ERROR launchd $LAUNCH_LABEL did not load. Run by hand: launchctl bootstrap $domain $LAUNCH_PLIST"
    return 1
  fi
}

# The shared rules and the Claude Code file that imports them. The OpenCode copy is in opencode_pairs.
rules_pairs() {
  echo "shared/AGENTS.md|$CLAUDE/AGENTS.md"
  echo "shared/AGENTS.md|$GEMINI_DIR/AGENTS.md"
  echo "claude/CLAUDE.md|$CLAUDE/CLAUDE.md"
}

# Emits "repo-relative-path|absolute-home-path" lines.
pairs() {
  opencode_pairs
  rules_pairs
  echo "ghostty/config.ghostty|$GHOSTTY_CONFIG"
  echo "ghostty/themes/opencode|$GHOSTTY_THEME"
  echo "claude/settings.json|$CLAUDE/settings.json"
  echo "claude/statusline-command.sh|$CLAUDE/statusline-command.sh"
  echo "claude/hooks|$CLAUDE/hooks"
  echo "claude/mods|$CLAUDE/mods"
  echo "claude/bin/handoff.mjs|$CLAUDE/bin/handoff.mjs"
  echo "claude/bin/push|$LOCAL_BIN/push"
  echo "claude/bin/next|$LOCAL_BIN/next"
  echo "dot-agents/skills|$AGENTS/skills"
  echo "dot-agents/.skill-lock.json|$AGENTS/.skill-lock.json"
  echo "workspace/colleague-output-style.md|$HOME/workspace/colleague-output-style.md"
  local f n d
  for f in "$REPO"/claude/agents/*.md; do
    n=$(basename "$f")
    echo "claude/agents/$n|$CLAUDE/agents/$n"
  done
  for d in "$REPO"/claude/skills/*/; do
    n=$(basename "$d")
    echo "claude/skills/$n|$CLAUDE/skills/$n"
  done
}

# newest <path>: YYYY-MM-DD of the newest file under path (path itself when it is a file)
# BSD stat/date (macOS) by default; GNU coreutils (Linux, Git Bash) has stat -c and date -d @epoch instead.
newest() {
  if stat --version >/dev/null 2>&1; then
    find "$1" -type f -not -name .DS_Store -exec stat -c '%Y' {} + 2>/dev/null | sort -n | tail -1 | xargs -I{} date -d @{} +%Y-%m-%d
  else
    find "$1" -type f -not -name .DS_Store -exec stat -f '%m' {} + 2>/dev/null | sort -n | tail -1 | xargs -I{} date -r {} +%Y-%m-%d
  fi
}

same() { # same <a> <b>: true when file/dir contents match
  local a="$1" b="$2"
  [ -e "$a" ] && [ -e "$b" ] || return 1
  if [ -d "$a" ]; then
    # Skip what EXCLUDES skips (grep: diff -x matches names, not paths).
    [ -d "$b" ] && [ -z "$(diff -rq -x .DS_Store -x '*.bak' -x tsconfig.json "$a" "$b" 2>&1 | grep -Ev '\.claude-plugin(: types$|/types/)' || true)" ]
  else
    [ -f "$b" ] && cmp -s "$a" "$b"
  fi
}

copy() { # copy <src> <dst>: rsync, with a backup of dst when it differs
  local src="$1" dst="$2"
  if same "$src" "$dst"; then log "  ok   $dst"; return; fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    local bak="$BACKUP${dst#"$HOME"}"
    log "  back $dst -> $bak"
    run mkdir -p "$(dirname "$bak")"
    run cp -R "$dst" "$bak"
    [ -L "$dst" ] && run rm "$dst"   # never copy into a symlink's target
  fi
  log "  copy $src -> $dst"
  run mkdir -p "$(dirname "$dst")"
  if [ -d "$src" ]; then
    run rsync -a "${EXCLUDES[@]}" "$src/" "$dst/"
  else
    run rsync -a "$src" "$dst"
  fi
}

# On a machine/<user> branch the repo copy of settings.json keeps autoMode.
on_machine_branch() { case "$(git -C "$REPO" branch --show-current 2>/dev/null)" in machine/*) return 0 ;; *) return 1 ;; esac; }

# settings.json: the repo copy has no autoMode block (it is machine-specific),
# except on a machine/<user> branch, where it keeps it.
# Install keeps the machine's existing autoMode; sync strips it (unless on that branch).
install_settings() {
  local src="$REPO/claude/settings.json" dst="$CLAUDE/settings.json" tmp
  if [ -f "$dst" ] && [ ! -L "$dst" ] && jq -e '.autoMode' "$dst" >/dev/null 2>&1; then
    tmp=$(mktemp)
    jq -s '.[0] + {autoMode: .[1].autoMode}' "$src" "$dst" > "$tmp"
    copy "$tmp" "$dst"; rm -f "$tmp"
  else
    copy "$src" "$dst"
  fi
}
sync_settings() {
  local src="$CLAUDE/settings.json" dst="$REPO/claude/settings.json" tmp
  if on_machine_branch; then
    copy "$src" "$dst"
  else
    tmp=$(mktemp)
    jq 'del(.autoMode)' "$src" > "$tmp"
    copy "$tmp" "$dst"; rm -f "$tmp"
  fi
}

# opencode.json: the repo owns only the keys in OPENCODE_KEYS. Everything else in the
# live file (providers, for example) belongs to the machine and is kept.
OPENCODE_KEYS='{model, agents, permissions, policies}'
install_opencode_config() {
  local src="$REPO/opencode/opencode.json" dst="$OPENCODE/opencode.json" tmp
  tmp=$(mktemp)
  if [ -f "$dst" ]; then
    jq -s ".[0] + (.[1] | $OPENCODE_KEYS)" "$dst" "$src" > "$tmp"
  else
    jq '{"$schema": "https://opencode.ai/config.json"} + .' "$src" > "$tmp"
  fi
  copy "$tmp" "$dst"; rm -f "$tmp"
}
sync_opencode_config() {
  local tmp
  tmp=$(mktemp)
  jq "$OPENCODE_KEYS" "$OPENCODE/opencode.json" > "$tmp"
  copy "$tmp" "$REPO/opencode/opencode.json"; rm -f "$tmp"
}
opencode_config_same() {
  cmp -s <(jq -S "$OPENCODE_KEYS" "$OPENCODE/opencode.json") <(jq -S "$OPENCODE_KEYS" "$REPO/opencode/opencode.json")
}
install_opencode() {
  while IFS='|' read -r src dst; do
    case "$src" in opencode/opencode.json) install_opencode_config ;; *) copy "$REPO/$src" "$dst" ;; esac
  done < <(opencode_pairs)
}

promote_usage_paths() {
  cat >&2 <<EOF
promote accepts one of these (absolute, ~/-prefixed, or the repo-relative form):
  $CLAUDE/CLAUDE.md                <-> claude/CLAUDE.md
  $CLAUDE/AGENTS.md                <-> shared/AGENTS.md
  $CLAUDE/settings.json            <-> claude/settings.json
  $CLAUDE/statusline-command.sh    <-> claude/statusline-command.sh
  $CLAUDE/hooks/<name>             <-> claude/hooks/<name>
  $CLAUDE/mods/<name>              <-> claude/mods/<name>
  $CLAUDE/bin/handoff.mjs          <-> claude/bin/handoff.mjs
  $LOCAL_BIN/{push,next}           <-> claude/bin/{push,next}
  $CLAUDE/agents/<name>.md         <-> claude/agents/<name>.md
  $CLAUDE/skills/<name>            <-> claude/skills/<name>  (real dir, not a symlink)
  $AGENTS/skills/<name>            <-> dot-agents/skills/<name>
  $AGENTS/.skill-lock.json         <-> dot-agents/.skill-lock.json
  $HOME/workspace/colleague-output-style.md <-> workspace/colleague-output-style.md
  $OPENCODE/opencode.json          <-> opencode/opencode.json  (model, agents, permissions and policies only)
  $OPENCODE/plugins/<name>         <-> opencode/plugins/<name>
  $OPENCODE/agents/<name>.md       <-> opencode/agents/<name>.md
  $OPENCODE/commands/<name>.md     <-> opencode/commands/<name>.md
  $OPENCODE/mcp-reconnect/<name>   <-> opencode/mcp-reconnect/<name>  (macOS)
  $LAUNCH_PLIST <-> opencode/mcp-reconnect/$LAUNCH_LABEL.plist  (macOS)
  $GHOSTTY_CONFIG <-> ghostty/config.ghostty
  $GHOSTTY_THEME <-> ghostty/themes/opencode
EOF
}

# promote_resolve <path>: sets PR_REPO (repo-relative) and PR_HOME (absolute
# home path), or prints an error and exits. Inverse of pairs(), extended to
# paths that don't exist in the repo yet.
promote_resolve() {
  local input="$1" p name
  p="${input%/}"                 # strip one trailing slash (directory args)
  [ -n "$p" ] || p="/"
  case "$p" in
    \~)   p="$HOME" ;;
    \~/*) p="$HOME/${p#\~/}" ;;
  esac
  case "$p" in
    "$CLAUDE/CLAUDE.md")               PR_REPO="claude/CLAUDE.md" ;;
    "$CLAUDE/AGENTS.md")               PR_REPO="shared/AGENTS.md" ;;
    "$CLAUDE/settings.json")           PR_REPO="claude/settings.json" ;;
    "$CLAUDE/statusline-command.sh")   PR_REPO="claude/statusline-command.sh" ;;
    "$CLAUDE/hooks/"*|"$CLAUDE/mods/"*)
      PR_REPO="claude/${p#"$CLAUDE"/}" ;;
    "$CLAUDE/bin/handoff.mjs")         PR_REPO="claude/bin/handoff.mjs" ;;
    "$LOCAL_BIN/push"|"$LOCAL_BIN/next")
      PR_REPO="claude/bin/${p##*/}" ;;
    "$CLAUDE/agents/"*.md)
      name="${p#"$CLAUDE"/agents/}"; PR_REPO="claude/agents/$name" ;;
    "$CLAUDE/skills/"*)
      name="${p#"$CLAUDE"/skills/}"; PR_REPO="claude/skills/$name" ;;
    "$AGENTS/skills/"*)
      name="${p#"$AGENTS"/skills/}"; PR_REPO="dot-agents/skills/$name" ;;
    "$AGENTS/.skill-lock.json")        PR_REPO="dot-agents/.skill-lock.json" ;;
    "$HOME/workspace/colleague-output-style.md")
      PR_REPO="workspace/colleague-output-style.md" ;;
    "$OPENCODE/opencode.json")         PR_REPO="opencode/opencode.json" ;;
    "$OPENCODE/plugins/"*)
      name="${p#"$OPENCODE"/plugins/}"; PR_REPO="opencode/plugins/$name" ;;
    "$OPENCODE/agents/"*.md)
      name="${p#"$OPENCODE"/agents/}"; PR_REPO="opencode/agents/$name" ;;
    "$OPENCODE/commands/"*.md)
      name="${p#"$OPENCODE"/commands/}"; PR_REPO="opencode/commands/$name" ;;
    "$OPENCODE/mcp-reconnect/"*)
      name="${p#"$OPENCODE"/mcp-reconnect/}"; PR_REPO="opencode/mcp-reconnect/$name" ;;
    "$LAUNCH_PLIST")                   PR_REPO="opencode/mcp-reconnect/$LAUNCH_LABEL.plist" ;;
    opencode/mcp-reconnect/*)          PR_REPO="$p" ;;
    "$GHOSTTY_CONFIG")                 PR_REPO="ghostty/config.ghostty" ;;
    "$GHOSTTY_THEME")                  PR_REPO="ghostty/themes/opencode" ;;
    ghostty/config.ghostty)            PR_REPO="$p" ;;
    ghostty/themes/opencode)           PR_REPO="$p" ;;
    opencode/opencode.json)            PR_REPO="$p" ;;
    opencode/plugins/*)                PR_REPO="$p" ;;
    opencode/agents/*.md)              PR_REPO="$p" ;;
    opencode/commands/*.md)            PR_REPO="$p" ;;
    claude/CLAUDE.md)                  PR_REPO="$p" ;;
    shared/AGENTS.md)                  PR_REPO="$p" ;;
    claude/settings.json)              PR_REPO="$p" ;;
    claude/statusline-command.sh)      PR_REPO="$p" ;;
    claude/hooks/*|claude/mods/*)      PR_REPO="$p" ;;
    claude/bin/handoff.mjs|claude/bin/push|claude/bin/next) PR_REPO="$p" ;;
    claude/agents/*.md)                PR_REPO="$p" ;;
    claude/skills/*)                   PR_REPO="$p" ;;
    dot-agents/skills/*)               PR_REPO="$p" ;;
    dot-agents/.skill-lock.json)       PR_REPO="$p" ;;
    workspace/colleague-output-style.md) PR_REPO="$p" ;;
    *)
      log "error: don't know how to promote '$input'"
      promote_usage_paths
      exit 2
      ;;
  esac
  case "$PR_REPO" in
    claude/CLAUDE.md)               PR_HOME="$CLAUDE/CLAUDE.md" ;;
    shared/AGENTS.md)               PR_HOME="$CLAUDE/AGENTS.md" ;;
    claude/settings.json)           PR_HOME="$CLAUDE/settings.json" ;;
    claude/statusline-command.sh)   PR_HOME="$CLAUDE/statusline-command.sh" ;;
    claude/hooks/*|claude/mods/*)
      PR_HOME="$CLAUDE/${PR_REPO#claude/}" ;;
    claude/bin/handoff.mjs)         PR_HOME="$CLAUDE/bin/handoff.mjs" ;;
    claude/bin/push|claude/bin/next) PR_HOME="$LOCAL_BIN/${PR_REPO##*/}" ;;
    claude/agents/*.md)
      name="${PR_REPO#claude/agents/}"; PR_HOME="$CLAUDE/agents/$name" ;;
    claude/skills/*)
      name="${PR_REPO#claude/skills/}"; PR_HOME="$CLAUDE/skills/$name"
      if [ -L "$PR_HOME" ]; then
        log "error: $PR_HOME is a symlink; promote $AGENTS/skills/$name instead"
        exit 2
      fi
      ;;
    dot-agents/skills/*)
      name="${PR_REPO#dot-agents/skills/}"; PR_HOME="$AGENTS/skills/$name" ;;
    dot-agents/.skill-lock.json)    PR_HOME="$AGENTS/.skill-lock.json" ;;
    workspace/colleague-output-style.md)
      PR_HOME="$HOME/workspace/colleague-output-style.md" ;;
    ghostty/config.ghostty)         PR_HOME="$GHOSTTY_CONFIG" ;;
    ghostty/themes/opencode)        PR_HOME="$GHOSTTY_THEME" ;;
    opencode/opencode.json)         PR_HOME="$OPENCODE/opencode.json" ;;
    opencode/plugins/*)
      name="${PR_REPO#opencode/plugins/}"; PR_HOME="$OPENCODE/plugins/$name" ;;
    opencode/agents/*.md)
      name="${PR_REPO#opencode/agents/}"; PR_HOME="$OPENCODE/agents/$name" ;;
    opencode/commands/*.md)
      name="${PR_REPO#opencode/commands/}"; PR_HOME="$OPENCODE/commands/$name" ;;
    "opencode/mcp-reconnect/$LAUNCH_LABEL.plist") PR_HOME="$LAUNCH_PLIST" ;;
    opencode/mcp-reconnect/*)
      name="${PR_REPO#opencode/mcp-reconnect/}"; PR_HOME="$OPENCODE/mcp-reconnect/$name" ;;
  esac
  if [ ! -e "$PR_HOME" ]; then
    log "error: $PR_HOME does not exist"
    exit 1
  fi
  case "$PR_REPO" in
    claude/skills/*)
      [ -d "$PR_HOME" ] || { log "error: $PR_HOME is not a directory"; exit 2; }
      ;;
  esac
}

# skill_link_ours <name>: true when ~/.claude/skills/<name> is the link link_skills makes
skill_link_ours() {
  [ -L "$CLAUDE/skills/$1" ] && [ "$(readlink "$CLAUDE/skills/$1" | sed 's:/*$::')" = "../../.agents/skills/$1" ]
}

# Skills the home lock lists but the repo dropped: no key in the repo lock and no
# folder in dot-agents/skills. Read the home lock before install overwrites it.
# Home-only skills (not in the home lock) never match. Prints one name per line.
dropped_skills() {
  local home_names repo_names n
  home_names=$(jq -r '.skills // {} | keys[]' "$AGENTS/.skill-lock.json" 2>/dev/null) || return 0
  repo_names=$(jq -r '.skills // {} | keys[]' "$REPO/dot-agents/.skill-lock.json" 2>/dev/null) || return 0
  while IFS= read -r n; do
    case "$n" in ""|.*|*[!A-Za-z0-9._-]*) continue ;; esac   # a plain folder name only
    if printf '%s\n' "$repo_names" | grep -qxF -- "$n"; then continue; fi
    [ -d "$REPO/dot-agents/skills/$n" ] && continue
    { [ -e "$AGENTS/skills/$n" ] || [ -L "$AGENTS/skills/$n" ] || skill_link_ours "$n"; } || continue
    echo "$n"
  done <<< "$home_names"
}

# Move each dropped skill into the backup (never delete) and remove its link.
prune_skills() {
  local n src bak
  for n in $(dropped_skills); do
    src="$AGENTS/skills/$n"; bak="$BACKUP/.agents/skills-removed/$n"
    if [ -e "$src" ] || [ -L "$src" ]; then
      log "  prune $src -> $bak"
      run mkdir -p "$(dirname "$bak")"
      run mv "$src" "$bak"
    fi
    if skill_link_ours "$n"; then
      log "  unlink $CLAUDE/skills/$n"
      run rm "$CLAUDE/skills/$n"
    fi
  done
}

# ~/.claude/skills/<name> -> ../../.agents/skills/<name> (relative, inside $HOME)
link_skills() {
  local d n dst
  for d in "$REPO"/dot-agents/skills/*/; do
    n=$(basename "$d")
    case " $SKIP_SKILLS " in *" $n "*) continue ;; esac
    dst="$CLAUDE/skills/$n"
    if skill_link_ours "$n"; then continue; fi
    if [ -e "$dst" ] || [ -L "$dst" ]; then
      log "  back $dst -> $BACKUP${dst#"$HOME"}"
      run mkdir -p "$BACKUP/.claude/skills"
      run mv "$dst" "$BACKUP/.claude/skills/$n"
    fi
    log "  link $dst -> ../../.agents/skills/$n"
    run mkdir -p "$CLAUDE/skills"
    run ln -s "../../.agents/skills/$n" "$dst"
  done
}

install_memory() {
  # Memory is per-machine and Claude writes to it, so copy once; never overwrite.
  # memory/<name>/ maps to ~/.claude/projects/<slug of $HOME/<name with - as />>/memory
  # e.g. memory/workspace-personal -> ~/workspace/personal, memory/workspace -> ~/workspace
  local name slug dst src
  for src in "$REPO"/memory/*/; do
    src=${src%/}; name=$(basename "$src")
    slug=$(printf '%s' "$HOME/$(printf '%s' "$name" | tr '-' '/')" | sed 's/[^A-Za-z0-9]/-/g')
    dst="$CLAUDE/projects/$slug/memory"
    if [ -e "$dst/MEMORY.md" ]; then
      log "  ok   $dst (exists, not touched)"
    else
      log "  copy $src -> $dst"
      run mkdir -p "$dst"
      run cp -R "$src/." "$dst/"
    fi
  done
}

preflight() {
  local missing=0 t
  for t in jq rsync claude git; do
    if ! command -v "$t" >/dev/null 2>&1; then log "  missing tool: $t"; missing=1; fi
  done
  [ "$missing" = 0 ] || { log "install the missing tools first (brew install jq gh node uv; then the Claude installer)"; exit 1; }
}

# Walk a backup tree and put every entry back where it came from.
restore_tree() {
  local dir="$1" e rel dst
  for e in "$dir"/* "$dir"/.[!.]*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    [ "$e" = "$ROLLBACK_DIR/.agents/skills-removed" ] && continue   # restore_pruned_skills owns it
    rel="${e#"$ROLLBACK_DIR"}"; dst="$HOME$rel"
    if [ -L "$dst" ]; then
      log "  unlink $dst"; run rm "$dst"
      log "  restore $dst"; run mv "$e" "$dst"
    elif [ ! -e "$dst" ]; then
      log "  restore $dst"; run mv "$e" "$dst"
    elif [ -d "$dst" ] && [ -d "$e" ] && [ ! -L "$e" ]; then
      restore_tree "$e"
    else
      log "  restore $dst (overwrite)"; run rm -rf "$dst"; run mv "$e" "$dst"
    fi
  done
}

# Put pruned skills back at ~/.agents/skills/<name> (not skills-removed) and relink them.
restore_pruned_skills() {
  local e n
  for e in "$ROLLBACK_DIR/.agents/skills-removed"/*; do
    [ -e "$e" ] || [ -L "$e" ] || continue
    n=$(basename "$e")
    if [ -e "$AGENTS/skills/$n" ] || [ -L "$AGENTS/skills/$n" ]; then
      log "  skip $AGENTS/skills/$n (exists; backup kept)"; continue
    fi
    log "  restore $AGENTS/skills/$n"
    run mkdir -p "$AGENTS/skills"; run mv "$e" "$AGENTS/skills/$n"
    case " $SKIP_SKILLS " in *" $n "*) continue ;; esac
    if [ ! -e "$CLAUDE/skills/$n" ] && [ ! -L "$CLAUDE/skills/$n" ]; then
      log "  link $CLAUDE/skills/$n -> ../../.agents/skills/$n"
      run mkdir -p "$CLAUDE/skills"; run ln -s "../../.agents/skills/$n" "$CLAUDE/skills/$n"
    fi
  done
}

# Sourced (by install.test.sh): define the functions only, run nothing.
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0

case "$MODE" in
  install)
    log "preflight"; preflight
    log "installing repo -> \$HOME (backups: $BACKUP)"
    log "skill prune"; prune_skills   # before the repo lock overwrites the home lock
    note_launch_agent
    while IFS='|' read -r src dst; do
      case "$src" in
        claude/settings.json) install_settings ;;
        opencode/opencode.json) install_opencode_config ;;
        *) copy "$REPO/$src" "$dst" ;;
      esac
    done < <(pairs)
    load_launch_agent
    log "skill links"; link_skills
    log "memory"; install_memory
    log "done. Next: ./install.sh plugins, then in claude run /doctor and /reload-skills"
    ;;
  sync)
    BACKUP="$REPO/.sync-backup"   # repo side is under git; no backup needed
    log "syncing \$HOME -> repo"
    while IFS='|' read -r src dst; do
      # These files have more than one home copy. Only the Claude one syncs back, so a stale copy cannot win.
      case "$dst" in "$GEMINI_DIR/AGENTS.md"|"$OPENCODE/AGENTS.md"|"$OPENCODE/guardrails/"*) continue ;; esac
      [ -e "$dst" ] || { log "  skip $dst (missing on this machine)"; continue; }
      case "$src" in
        claude/settings.json) sync_settings ;;
        opencode/opencode.json) sync_opencode_config ;;
        *) copy "$dst" "$REPO/$src" ;;
      esac
    done < <(pairs)
    rm -rf "$REPO/.sync-backup"
    log "done. Review with: git status && git diff"
    ;;
  promote)
    if [ ${#PROMOTE_ARGS[@]} -eq 0 ]; then
      sed -n '2,19p' "$0" >&2
      exit 2
    fi
    BACKUP="$REPO/.sync-backup"   # repo side is under git; no backup needed
    log "promoting \$HOME -> repo"
    for raw in "${PROMOTE_ARGS[@]}"; do
      promote_resolve "$raw"
      case "$PR_REPO" in
        claude/settings.json) sync_settings ;;
        opencode/opencode.json) sync_opencode_config ;;
        *) copy "$PR_HOME" "$REPO/$PR_REPO" ;;
      esac
    done
    rm -rf "$REPO/.sync-backup"
    log "done."
    git -C "$REPO" status --short
    log "review with: git diff   then: git add <paths> && git commit"
    ;;
  check)
    while IFS='|' read -r src dst; do
      if [ -L "$dst" ]; then log "  LINK    $dst (symlink; expected a real file)"
      elif [ "$src" = claude/settings.json ] && [ -f "$dst" ] && {
             if on_machine_branch; then cmp -s <(jq -S . "$dst") <(jq -S . "$REPO/$src")
             else cmp -s <(jq -S 'del(.autoMode)' "$dst") <(jq -S . "$REPO/$src"); fi
           }; then log "  ok      $dst"
      elif [ "$src" = opencode/opencode.json ] && [ -f "$dst" ] && opencode_config_same; then log "  ok      $dst"
      elif same "$REPO/$src" "$dst"; then log "  ok      $dst"
      elif [ -e "$dst" ]; then log "  DIFF    $dst (repo $(newest "$REPO/$src"), home $(newest "$dst"))"
      else log "  MISSING $dst"; fi
    done < <(pairs)
    for n in $(dropped_skills); do log "  PRUNE   $AGENTS/skills/$n (dropped from the repo lock)"; done
    if is_macos; then
      if launch_agent_loaded; then log "  ok      launchd $LAUNCH_LABEL (loaded)"
      else log "  NOTLOADED launchd $LAUNCH_LABEL (fix: ./install.sh opencode)"; fi
      if [ -f "$LAUNCH_STATUS" ]; then log "  status  $(tr '\n' ' ' < "$LAUNCH_STATUS")"; fi
    fi
    ;;
  opencode)
    # The guardrail plugin blocks every checked call without jq, so stop here instead.
    command -v jq >/dev/null 2>&1 || { log "missing tool: jq (brew install jq)"; exit 1; }
    log "installing OpenCode config repo -> \$HOME (backups: $BACKUP)"
    note_launch_agent
    install_opencode
    load_launch_agent
    log "done. Check with: opencode debug config"
    ;;
  rules)
    log "installing shared rules repo -> \$HOME (backups: $BACKUP)"
    while IFS='|' read -r src dst; do
      copy "$REPO/$src" "$dst"
    done < <(rules_pairs; echo "shared/AGENTS.md|$OPENCODE/AGENTS.md")
    log "done. Rules load in new sessions."
    ;;
  plugins)
    for m in warpdotdev/claude-code-warp; do
      log "marketplace add $m"; run claude plugin marketplace add "$m" || true
    done
    for p in frontend-design@claude-plugins-official warp@claude-code-warp; do
      log "plugin install $p"; run claude plugin install "$p" || true
    done
    log "Antigravity CLI (agy) for deep-rational-thinker-gemini: install it and sign in, then check with: agy usage"
    ;;
  rollback)
    if [ -z "$ROLLBACK_DIR" ]; then
      ROLLBACK_DIR=$(find "$BACKUP_ROOT" -maxdepth 1 -name 'ccsetup-*' 2>/dev/null | sort | tail -1 || true)
    fi
    [ -n "$ROLLBACK_DIR" ] && [ -d "$ROLLBACK_DIR" ] || { log "no backup dir found"; exit 1; }
    ROLLBACK_DIR="$(cd "$ROLLBACK_DIR" && pwd)"
    log "rolling back from $ROLLBACK_DIR"
    LAUNCH_CHANGED=0   # the backup holds an older plist: launchd must reload it after the restore
    if [ -e "$ROLLBACK_DIR${LAUNCH_PLIST#"$HOME"}" ]; then LAUNCH_CHANGED=1; fi
    restore_pruned_skills
    restore_tree "$ROLLBACK_DIR"
    if [ "$LAUNCH_CHANGED" = 1 ]; then load_launch_agent; fi
    log "done. Leftover (should be empty):"; find "$ROLLBACK_DIR" -mindepth 1 | head
    ;;
esac
