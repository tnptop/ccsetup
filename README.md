# ccsetup

This repo is the shared Claude Code setup standard. `install.sh` copies its files into
`$HOME`. Nothing in `$HOME` points back at the repo, so moving or deleting the repo never
breaks Claude. The copy in `$HOME` is allowed to deviate per machine — that's expected.
When a local change should apply on every machine, promote only that path back into the
repo with `./install.sh promote <path>` or the `/promote-to-shared` skill, then review,
commit, and push.

## Layout

| Repo path | Copied to | Notes |
|---|---|---|
| `shared/AGENTS.md` | `~/.claude/AGENTS.md`, `~/.gemini/AGENTS.md` (Antigravity CLI), `~/.config/opencode/AGENTS.md` | Rules for every tool. `sync` and `promote` read only the `~/.claude` copy |
| `claude/CLAUDE.md` | `~/.claude/CLAUDE.md` | Imports `AGENTS.md`, then adds the rules only Claude Code can follow |
| `claude/settings.json` | `~/.claude/settings.json` | Machine-specific `autoMode.environment` is stripped |
| `claude/hooks/` | `~/.claude/hooks/` | All hooks need `jq`. `token-limit-exclude` is the machine overlay for `token-limit.sh`; per-repo rules go in `<repo>/.claude/token-limit-exclude`. `session-title.sh` names the session once: from the claimed task, else from the first prompt that is not a `/` command. |
| `claude/statusline-command.sh` | `~/.claude/statusline-command.sh` | Needs `jq` |
| `claude/mods/anchor-band` | `~/.claude/mods/anchor-band` | Desktop app band that shows the folder and task anchor from `statusline-command.sh`. Hidden in the terminal. Loaded through `CLAUDE_CODE_PLUGIN_DIRS` in `settings.json` |
| `claude/bin/{push,next}`, `claude/bin/handoff.mjs` | `~/.local/bin/{push,next}`, `~/.claude/bin/handoff.mjs` | Run the command the agent handed over (see Day to day). Needs `node`, and `~/.local/bin` on the PATH |
| `claude/agents/*.md` | `~/.claude/agents/*.md` | All agents are copied |
| `claude/skills/{park,claim-task,promote-to-shared}` | `~/.claude/skills/...` | Hand-written skills that live in `~/.claude/skills` |
| `dot-agents/skills/` | `~/.agents/skills/` | Skills installed with the `skills` CLI, plus 6 hand-written ones. `~/.claude/skills/<name>` gets a relative symlink to each |
| `dot-agents/.skill-lock.json` | `~/.agents/.skill-lock.json` | Lets `npx skills update` keep working |
| `ghostty/config.ghostty` | `~/Library/Application Support/com.mitchellh.ghostty/config.ghostty` | macOS path. Needs the `font-monaspace` cask |
| `ghostty/themes/opencode` | `~/.config/ghostty/themes/opencode` | Colors from OpenCode's built-in theme |
| `workspace/colleague-output-style.md` | `~/workspace/colleague-output-style.md` | Referenced by `shared/AGENTS.md` |
| `memory/<name>/` | `~/.claude/projects/<slug>/memory/` | `workspace` and `workspace-personal` today; `-` in the name means `/` under `$HOME`. Copied once, never overwritten. `sync` does not copy memory back; refresh by hand with `rsync` before a migration |

Not in the repo on purpose: `~/.claude.json` (login, machine ID), `settings.local.json`,
the `autoMode` block of `settings.json` (machine-specific; on the 2026 work Mac it also carries a `soft_deny` list, copy that by hand),
`task-anchors/`, session history, plugin caches.

## New Mac (about 30 minutes)

1. Tools:

   ```sh
   brew install jq gh node uv
   curl -fsSL https://claude.ai/install.sh | bash
   claude   # log in once, then exit
   ```

2. Clone and link:

   ```sh
   git clone git@github.com:tnptop/ccsetup.git ~/workspace/personal/ccsetup
   cd ~/workspace/personal/ccsetup
   ./install.sh --dry-run   # review
   ./install.sh
   ./install.sh plugins
   ```

3. Verify inside `claude`: run `/doctor`, `/reload-skills`, then send one prompt.
   The statusline and the TASK ANCHOR block in the prompt confirm the hooks work.

## Day to day

- Edit files under `~/.claude` as usual.
- `./install.sh --check` lists files that differ between `~/.claude` and the repo.
- `./install.sh promote <path>...` copies only those paths from `$HOME` into the repo (new files included).
- `./install.sh sync` copies everything from `$HOME` into the repo at once. Use it for a full re-baselining, not for day-to-day sharing — `promote` is for that.
- `! push` and `! next` run the command that the agent handed over in its last reply. Use them where a long command breaks, for example on a phone. They read the session transcript and pick only from the code spans of that reply. No model is involved.
  - `push` picks a `git push` in the shape that `push-gate.sh` accepts. When the command has no `cd`, it runs in the worktree that has the branch. `next` picks any other command that can run.
  - When there is more than one choice, they print a numbered list and run nothing. `next` puts the commands with the `!` prefix first. `push 2` or `next 2` then runs item 2. `-n` (or `--dry-run`) shows the pick and the guardrail result, and runs nothing.
  - `block-dangerous-git.sh` and `push-gate.sh` check the command first, as for an agent. A command that succeeded does not run again for the same reply. The record is `~/.claude/handoff/done`.
  - When `CLAUDE_CODE_SESSION_ID` is not set (OpenCode), they take the newest session of the folder. They refuse when 2 or more sessions there changed in the last 10 minutes. The session files of subagents, which are in the same folder, do not count.
  - `push-gate.sh` blocks `push`, `next`, `.local/bin/push`, `.local/bin/next` and `handoff.mjs` in an agent's shell. For the Next.js command line, an agent uses `npx next` or `node_modules/.bin/next`.
  - Test with `node claude/bin/handoff.test.mjs`.
- On the other machine: `git pull`, then `./install.sh`. Files it overwrites are backed up under `~/.claude/backups/ccsetup-<timestamp>/`.
- A full `./install.sh` overwrites this machine's local deviations (backups land under `~/.claude/backups/ccsetup-<timestamp>/`), so after `git pull`, prefer copying single files by hand when this machine has intentional deviations.
- `./install.sh --rollback` restores the newest backup.
- `./install.sh` also prunes skills that the repo dropped. A skill is pruned when the old `~/.agents/.skill-lock.json` lists it, the repo lock does not, and `dot-agents/skills/` has no folder for it. Install moves its folder to `~/.claude/backups/ccsetup-<timestamp>/.agents/skills-removed/` and removes its `~/.claude/skills/` link. Skills that only this machine has are not in the lock, so install never touches them. `./install.sh --check` prints a `PRUNE` line for each skill that install would prune. Test with `bash install.test.sh`.

`settings.json` is special: the `autoMode` block is machine-specific. `sync` strips it,
`install` keeps whatever the machine already has.

### Updating third-party skills

Do not run `npx skills` in your real `~` and then `sync`. `sync` would copy the skills that only this machine has into the repo. Use a scratch home instead:

1. Make a scratch dir. Fill it from main: `git archive origin/main dot-agents | tar -x -C <scratch>`. Then move `dot-agents/skills` to `<scratch>/.agents/skills`, and `dot-agents/.skill-lock.json` to `<scratch>/.agents/.skill-lock.json`.
2. Run `HOME=<scratch> npx skills update -g -y` (or `add` or `remove`, with `-g -y`).
3. Read the skills.sh audit flags in the output. Read the diff of each changed skill.
4. On a new branch from main, copy the result into the repo: `rsync -a --delete <scratch>/.agents/skills/ dot-agents/skills/` and copy the lock to `dot-agents/.skill-lock.json`.
5. Open a PR. After it merges, run `./install.sh` on each machine. Install prunes the skills that the lock dropped.

When a newer upstream skill replaces an older one, keep the newer one and remove the older one. Do this even when the older one is turned off. Also remove its `skillOverrides` entry in `claude/settings.json` and its name in `SKIP_SKILLS` in `install.sh`.

## Machine branches

`main` holds only what every machine shares. Each machine keeps its own state on a
branch named `machine/<user>`, for example `machine/thanapbh` for the work Mac.

What goes where:

| Goes to `main` | Stays on `machine/<user>` |
|---|---|
| CLAUDE.md rules, agents, hooks, skills | The `autoMode` block of `settings.json` (org context, `soft_deny`) |
| Preferences in `settings.json`: theme, skill toggles | Pointer files to paths that exist only on that machine |
| Memory seed under `memory/` | Backups and `.bak` files |

How to work with a machine branch:

1. Make the shared change on a branch off `main`, or promote it with `./install.sh promote <path>`. Merge that into `main`.
2. On the machine branch, run `git merge main`. Fix conflicts in favour of `main` unless the line is machine-only.
3. Commit machine-only files directly on the machine branch. Never merge the machine branch into `main`.
4. On a new machine, start from `main`, run `./install.sh`, then create `machine/<user>` for that machine's own state.

## OpenCode

OpenCode's Claude Agent provider ignores `~/.claude/settings.json` and turns Claude Code hooks off, so the guardrails need their own install:

    ./install.sh opencode

This touches only `~/.config/opencode`, plus one LaunchAgent on macOS:

- `opencode/opencode.json` holds `model`, `agents`, `permissions` and `policies` (OpenCode v2 format). Install merges those four keys into the live file and keeps everything else, such as providers. `sync` and `promote` copy only those four keys back.
- The default model is set twice. The root `model` cannot carry an effort level, so `agents.build` and `agents.plan` select `claude-agent/claude-opus-5-5#high`.
- `opencode/agents/` holds the OpenCode versions of `claude/agents/`. Keep the description and prompt the same in both; only the settings above them differ. Check with `node opencode/agents.test.mjs`.
- `opencode/plugins/ccsetup-guardrails.js` runs `block-dangerous-git.sh` and `push-gate.sh` (which also blocks the user's `push` and `next` tools) on shell calls, and `token-limit.sh` on write and edit calls. Install copies them from `claude/hooks/` to `~/.config/opencode/guardrails/`, so this works on a machine whatever its `~/.claude` holds. `sync` skips those copies: edit the scripts in `claude/hooks/`, then install again. It blocks if a script or `jq` is missing, or if a script fails. On Windows, it runs the scripts with Git Bash: `CCSETUP_BASH` if you set it, else `bin\bash.exe` in the Git for Windows folder found from `git --exec-path`. It does not use the `bash` on the Windows PATH, because that is often the WSL launcher. It blocks if Git Bash is not found.
- `opencode/plugins/verbosity-toggle/` makes `ctrl+y` switch transcript verbosity between low and medium. It edits `session.verbosity` in `~/.config/opencode/cli.json`. Test with `node opencode/verbosity-toggle.test.mjs`.
- `opencode/plugins/ccsetup-anchor/` brings the task anchor to OpenCode. It runs `~/.claude/hooks/task-anchor.sh` in place on each prompt, after each turn, after each tool call, and when a session is deleted. It adds the hook's text to the prompt. It also gives the model the `Context Size` and `Task Anchor` sections of `CLAUDE.md`, the rules for writing a memory, and `MEMORY.md`. It reads them from `$CLAUDE_CONFIG_DIR`, or from `~/.claude` when that is not set. A config dir can mirror `~/.claude`: its `settings.json` is a link to `~/.claude/settings.json`. Then the memory comes from `~/.claude/projects/<slug>/memory`, so two Claude accounts on one machine share one memory per project. It fails open: if a script is missing, fails, or times out, the prompt goes through unchanged. `opencode/commands/park.md` and `opencode/commands/claim-task.md` add `/park` and `/claim-task`, which read the skills in `~/.claude/skills`. Test with `node opencode/anchor.test.mjs`.
  Its `tui.jsx` adds a `Task` block to the sidebar, like the Claude Code status line: the task this session owns (slug, status, the full `next:` text, and the step when there is one), or `no task claimed (N in index)`. A subagent session shows its parent's task. The block comes after the built-in blocks, because OpenCode has no way to put it directly after Context. It also replaces the sidebar footer with two lines: the folder, and the git branch. OpenCode compiles `.jsx` plugins itself, so there is no build step. Test the file logic in `sidebar.js` with `node opencode/anchor-sidebar.test.mjs`.
  It also adds a `Quota` block under the `Task` block. The block shows the usage limits of the Claude plan and of the Gemini models in the Antigravity CLI (`agy`). Each window has one line with a bar, the used percent, and the reset time. The windows are the 5-hour window, the weekly window, and the weekly limit of one model (for example `Fable`). For Claude, `quota.js` reads the numbers from the usage endpoint `api.anthropic.com/api/oauth/usage`. The endpoint is not documented, so a provider update can break the block. The block then shows `unavailable`, and nothing else fails. It reads the Claude token from the macOS keychain entry of the config directory: `$CLAUDE_CONFIG_DIR`, then `env.CLAUDE_CONFIG_DIR` in `~/.config/opencode/service.json`, then `~/.claude`. On other systems, it reads `.credentials.json` in that directory. It never refreshes a token: an expired token shows `token expired` until Claude Code refreshes it. For Gemini, it runs `agy usage --json` (the `agy` on the PATH, else `~/.local/bin/agy`, with a 15-second timeout) and shows only the `Gemini Models` group. It reads no token and makes no request itself. When `agy` is not installed, the Gemini rows are hidden. A read uses no quota. It never logs a response. It reads every 5 minutes and after a turn, at most once a minute, and it waits longer after an error. The paths on Windows are not tested yet. Test with `node opencode/quota.test.mjs`.
- `opencode/mcp-reconnect/` (macOS only) reconnects MCP servers that stay `failed` after the Mac sleeps. When the Mac wakes, OpenCode 2.4.6 tries each server once, before DNS works again. It then never tries again (upstream issue [#52237](https://github.com/anomalyco/opencode/issues/52237), fix [#54378](https://github.com/anomalyco/opencode/pull/54378)). Remove this folder when that fix ships.
  - Install copies `mcp-reconnect.sh` to `~/.config/opencode/mcp-reconnect/`. It copies the LaunchAgent `com.ccsetup.opencode-mcp-reconnect.plist` to `~/Library/LaunchAgents/` and loads it. It reloads the agent only when the plist changed.
  - The agent runs the script every 60 seconds, at login, and when the network changes. The script asks the running OpenCode service for each open folder and its MCP servers. It reconnects only servers with the status `failed`. A server you disconnect in `/mcps` has the status `disabled`, so it stays off.
  - It never starts the service. It first checks the `pid` in `~/.local/state/opencode/service.json`, because `opencode api` starts a service when none runs.
  - A server that fails again waits longer before the next try: 60 seconds, then twice as long each time, up to 30 minutes. A network change makes the next try happen at once, and the wait starts again at 60 seconds. The count of failed tries stays, so a server that still fails after a network change stays an error.
  - It fails loudly. Each action and error is one `key=value` line in `~/Library/Logs/ccsetup/opencode-mcp-reconnect.log`. Each `ERROR` line has a `hint=` that names the fix. `opencode-mcp-reconnect.status` in the same folder holds the last run's result. Its `failing=` line names each server that still fails after 5 tries, and its folder; while that line is not empty, the result stays `error`, also between retries. The exit code is 1 after an error, so `launchctl print gui/$(id -u)/com.ccsetup.opencode-mcp-reconnect` shows it. A macOS notification appears once when the result changes to error, and again only after the result was ok in between. Errors include: 5 failed tries in a row for one server, a server that needs sign-in, and a missing OpenCode API endpoint (OpenCode changed its API).
  - `./install.sh --check` shows whether the agent is loaded and prints the last status. Test with `bash opencode/mcp-reconnect.test.sh`.

Test with `node opencode/guardrails.test.mjs`.

These rules catch mistakes. They are not a sandbox: the policy patterns match command text, so a script file or a shell variable can still get past them, and text that only mentions a blocked command is blocked too. The patch tool skips the token limit.

## Windows

The Windows machine was synced by hand on 2026-09-28. Its own state is on
`machine/tgcru`: hook and status line commands through Git Bash, the
`block-deletions.ps1` hook, and a smaller `.skill-lock.json`.
`docs/2026-07-25-mac-to-windows-sync.md` describes the earlier manual sync.

How the setup works on Windows:

- Skills live in `~/.agents/skills`, which the Antigravity CLI also reads. Each
  `~/.claude/skills/<name>` is a junction to that folder.
- Hooks and the status line run under Git Bash
  (`C:\Program Files\Git\bin\bash.exe`).
- `.gitattributes` keeps `*.sh` files at LF line endings. With CRLF endings,
  bash fails on them.

`install.sh` does not run on Windows yet:

- It needs `rsync`, and Git Bash does not include it.
- In `--check`, the repo and home dates are empty, because `stat -f` means
  something different in GNU `stat`.
- In Git Bash, `ln -s` copies the folder unless
  `MSYS=winsymlinks:nativestrict` is set.

Plan: an `install.ps1` that mirrors `install.sh` using junctions, with hooks
running under Git Bash.
