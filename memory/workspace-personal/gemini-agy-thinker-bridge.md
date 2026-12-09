---
name: gemini-agy-thinker-bridge
description: deep-rational-thinker-gemini bridges to the Antigravity CLI agy (gemini-4-neon-high, read-only) and runs in parallel with the Opus deep-rational-thinker; replaced the Codex bridge on 2026-12-09; read-only flags and traps
metadata:
  type: project
---

Since 2026-12-09 `deep-rational-thinker-gemini` (Claude Code and OpenCode agent files in [[ccsetup-config-repo]]) delegates to the Antigravity CLI `agy` with model `gemini-4-neon-high`, read-only. It is an independent PEER of the Opus `deep-rational-thinker`, not a replacement: the user wants both run in parallel for a second opinion.

**Why:** it replaced `deep-rational-thinker-codex` (Codex CLI bridge, 2026-09-08 to 2026-12-09) because the user cancelled ChatGPT Plus. The quota bar's Codex row became a `gemini` row from `agy usage --json` at the same time.

**How to apply:**
- Verified read-only run (agy 1.5.27, `~/.local/bin/agy`): cwd = a fresh empty dir, never the repo; `--model gemini-4-neon-high --output-format json --print-timeout <N>s --settings '{"permissions":{"allow":["read_file(*)"],"deny":["write_file(*)","command(*)"]}}' --print="$(cat prompt.md)"`. Writes and shell are denied; `read_file` works on any absolute path.
- Traps: never `--sandbox` (it auto-approves shell commands; a test created a git branch in the repo). Never `--mode plan` (headless it denies reads and ends after one turn). Only the exact `write_file(*)` deny blocks writes; `write_file`, `write_file(/**)`, `write_file(<dir>/**)` do not.
- No stdin for text prompts (`-p -` is the literal prompt `-`); pass the prompt as one `--print=` argument. Resume with `--conversation <id>` and pass `--settings` again.
- Gemini has no list or search tool without shell: the bridge pastes `ls`/`rg`/`git` output and absolute paths into the prompt.
- Pre-flight: `agy usage --json` exits 0 with status SUCCESS (about 4 s, no quota).
- CLAUDE.md high-stakes rule: pair = Opus `deep-rational-thinker` + `deep-rational-thinker-gemini`; on `GEMINI UNAVAILABLE` (quota etc.) fallback = second Opus thinker, same prompt, disclosed in synthesis.
