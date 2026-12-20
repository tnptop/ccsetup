# Reviewer inputs

Both reviewer agents (`code-reviewer` and `code-reviewer-gemini`) read their inputs from the caller's prompt by these rules.

- **Repo:** the repo path the prompt names. Else `git rev-parse --show-toplevel` from the current working directory (cwd).
- **Fixed point (ref)** or **pack path.** One of the two is required. A pack is a directory that another caller built. It is shared and read-only: never write into it.
- **Scratch dir** (optional): a directory the caller gives for your work files. Without one, your first step makes one with `mktemp -d`. It may be shared with another reviewer, so every file you write there starts with your prefix (`claude-` or `gemini-`).
- **Spec** (optional). Use the first one that exists:
  1. the spec path in the prompt;
  2. `spec.md` in the pack;
  3. none: the report says "no spec available" in `spec_note`.
- **Brief** (optional): review text in the prompt, or a path to a brief file.
- **Output format** (optional): the prompt's own finding format.
- **Standards sources** (optional): files the caller lists as the repo's standards (for example its own review skill). A listed file that does not exist goes in `not_checked` with "file not found". Go on with the rest.
- **Repo-specific rules** (optional): anything else the prompt says about what to check.

**Use everything the caller gives.** Every standards source and every repo-specific rule from the prompt applies, next to the standards files you find yourself. Never drop one.

**The prompt's brief wins.** A brief or an output format in the prompt wins over the default brief. Without one, the review follows the default brief at `~/.agents/skills/cross-review/references/brief.md`.
