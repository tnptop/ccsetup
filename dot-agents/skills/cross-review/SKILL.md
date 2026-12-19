---
name: cross-review
description: Review a diff since a fixed point with Claude and Gemini 4 Neon in parallel, merge their findings, and compute a rule-based verdict. Use only when the user asks for a cross review, a Gemini review, or a two-model review.
---

# Cross review

Two reviewers check the same diff in parallel: `code-reviewer` (Claude Opus) and `code-reviewer-gemini` (Gemini 4 Neon through `agy`). They get the same prompt and the same context pack. They never see each other's output. This skill runs in the main session: it builds the inputs, merges the two reports, and computes the verdict.

Why the main session and not a runner agent: a runner would summarize away the disagreement, and subagents cannot ask the user.

Paths used below:

- Default brief: `~/.agents/skills/cross-review/references/brief.md`. Pass it expanded (`$HOME/...`), because Gemini cannot expand `~`.
- Pack script: `~/.agents/skills/cross-review/scripts/build-pack.sh`.
- Spot-check script: `~/.agents/skills/cross-review/scripts/spot-check.py`.
- Run log: `~/.local/state/cross-review/runs.jsonl`.

The Bash tool keeps no variables between calls. Every block below sets the variables it uses at its top. Replace each `<...>` with the real value.

## 1. Pin the fixed point

1. Use the fixed point the user gave (a commit, branch, tag, or `HEAD~5`).
2. If they gave none, ask. Suggest `origin/main` after `git fetch`.
3. Check it before you spawn anything. A bad ref, a missing merge-base, or an empty diff fails here, not inside two agents.

```bash
REPO="$(git rev-parse --show-toplevel)"; REF="<ref>"; echo "REPO=$REPO"
git -C "$REPO" rev-parse --verify --quiet "$REF^{commit}" >/dev/null || echo "REF DOES NOT RESOLVE"
git -C "$REPO" merge-base "$REF" HEAD >/dev/null || echo "NO MERGE-BASE"
git -C "$REPO" diff --merge-base "$REF" --stat
git -C "$REPO" -c core.quotePath=false ls-files --others --exclude-standard
```

Stop when the ref does not resolve, when there is no merge-base, or when both the diff and the untracked list are empty.

## 2. Find the spec and the standards

**Spec**, in this order:

1. A ticket or issue id in the commit messages (`git -C "$REPO" log "$REF..HEAD"`). Fetch it with the tracker tool you have, and save the text to a file.
2. A path the user gave.
3. A plan under `docs/plans/` (or `docs/`, `specs/`) that matches the branch or the feature.
4. Else ask the user. They may say there is none. Then the reviewers write "no spec available".

Never build a spec from the code.

**Standards sources.** List the files that exist: `AGENTS.md`, `CLAUDE.md`, `CONTRIBUTING.md`, `CODING_STANDARDS.md`, and the repo's own review skill if it has one (for example under `.agents/skills/` or `.claude/skills/`). Put repo-specific review goals into the prompt (step 4). Never edit `brief.md` for one repo.

## 3. Build the context pack once

Build one pack with the shared script, so both reviewers get the same inputs. The script checks the ref, the merge-base, and the diff again. It prints the pack path, or `build-pack: <reason>` on failure.

```bash
REPO="<REPO from step 1>"; REF="<ref>"; SPEC="<spec path, or empty>"
SCRATCH="$(mktemp -d)"; echo "SCRATCH=$SCRATCH"
BUILD="$HOME/.agents/skills/cross-review/scripts/build-pack.sh"
if [ ! -f "$BUILD" ]; then echo "BUILD-PACK MISSING: $BUILD (the cross-review skill is not installed; run install.sh)"
elif [ -n "$SPEC" ]; then bash "$BUILD" --repo "$REPO" --ref "$REF" --out "$SCRATCH/pack" --spec "$SPEC"
else bash "$BUILD" --repo "$REPO" --ref "$REF" --out "$SCRATCH/pack"; fi
```

Write the `SCRATCH` path down. The pack has `diff.patch` (tracked changes only), `untracked.txt` and `changed-files.txt` (absolute paths), `deleted-files.txt` (repo-relative), `commits.txt`, `meta.txt`, `symbols.txt`, `callers.txt`, and `spec.md` when a spec was given. Both reviewers share the pack and treat it as read-only. Each writes only its own files in the scratch dir: `claude-*` and `gemini-*`. `diff.patch` leaves out untracked files; both reviewers read them through `untracked.txt`. The callers search is best effort and capped. Add any other file the reviewers need to the pack (for example check results; see "Inside another review skill").

## 4. Spawn both reviewers in parallel

Spawn `code-reviewer` and `code-reviewer-gemini` **in one message**, with the **identical prompt**. Record the time before you spawn. Write every line of the prompt. When you have nothing for a line, write `none`; never leave a line out.

```text
Review the diff in this repo.
Repo: <absolute repo path>
Ref: <ref>
Pack: <SCRATCH>/pack
Scratch dir: <SCRATCH>
Spec: <absolute spec path, or "none - write 'no spec available' in spec_note">
Brief: read <absolute path of brief.md>   (or: the brief text, pasted in full)
Standards sources: <absolute paths>
Repo-specific rules: <text, or "none">
```

Both reviewers write to the same scratch dir under different names: `claude-findings.json` and `gemini-findings.json`. Each returns the path of its file and a short table. Read the two files; do not rely on the tables.

Never show one reviewer the other's output. Never send a follow-up that quotes the other reviewer.

If `code-reviewer-gemini` returns `GEMINI UNAVAILABLE`, or `code-reviewer` fails or returns `REVIEW NOT RUN:`, see step 7. Do not retry either one.

## 5. Merge the two reports

1. **Tag each finding** by source: `C` (Claude only), `G` (Gemini only), or `C+G` (both).
2. **Merge findings with the same root cause** into one, tagged `C+G`. Keep every id from both sides (for example `B2/B1`). Same file and line alone is not the same root cause. When unsure, keep them apart.
3. **Keep each tag with its side.** On a `C+G` finding, a tag that both sides carry stays plain (`Unverifiable`). A tag that only one side carries is shown with that side, for example `Unverifiable (G only)` or `Pre-existing (C only)`. A one-side tag removes only that side from the verdict (step 6), not the whole finding.
4. **When the merged sides differ in severity:** show both, for example `P1 (C) / P2 (G)`. Keep each side's own severity, evidence type, and tags. Step 6 judges each side on its own.
5. **Spot-check every `file:line`** in both files with the shared script (below). It reads the file and line values in Python, so no value from a reviewer reaches the shell. It checks that the path is in the repo and that the line exists (at the merge-base for a deleted file). It prints each finding's evidence next to the cited lines, and adds the tag `UNVERIFIED REFERENCE` to each mismatch in the JSON file. The script clears the tag when a reference now checks out, so mark evidence mismatches by hand only after the last script run. Then compare each `quoted` finding's evidence with the printed lines, and mark a mismatch `UNVERIFIED REFERENCE` too. Never drop a finding. A side with `quoted` evidence and `UNVERIFIED REFERENCE` counts as `inferred`.
6. Combine the two change summaries, "Checked and found fine", "Not checked", `spec_note`, and `omitted`. Keep a disagreement visible: write what each side said.

Run the spot-check once per file:

```bash
SCRATCH="<SCRATCH from step 3>"; PACK="$SCRATCH/pack"
SPOT="$HOME/.agents/skills/cross-review/scripts/spot-check.py"
if [ ! -f "$SPOT" ]; then echo "SPOT-CHECK MISSING: $SPOT (the cross-review skill is not installed; run install.sh)"
else for f in "$SCRATCH/claude-findings.json" "$SCRATCH/gemini-findings.json"; do
  if [ -f "$f" ]; then python3 -I "$SPOT" --findings "$f" --pack "$PACK"; else echo "NO FILE: $f"; fi; done; fi
```

When the script is missing, check each reference by hand with `sed -n 'N,Mp' <file>`, and say in the report that the script was missing.

## 6. Compute the verdict

The verdict is rule-based. You compute it here. Never take a verdict from a reviewer.

Judge each side of a finding on its own. A `C` or `G` finding has one side. A `C+G` finding has two.

1. **A side counts** when it carries none of the exclusion tags `Pre-existing`, `Unverifiable`, and `Question`.
2. **Leave a finding out** of the verdict only when no side counts.
3. **Apply the rules below to each counting side alone:** its own severity and its own evidence type. A side with `quoted` evidence and `UNVERIFIED REFERENCE` counts as `inferred`.
4. **A finding gives the strongest result** among its counting sides: Blocked, then Needs Changes, then LGTM. The verdict is the strongest result among all findings.

| Rule for one counting side (first match wins) | Result |
|---|---|
| P0 or P1 with `quoted` evidence | **Blocked** |
| P2, or P0 or P1 with `inferred` evidence | **Needs Changes** |
| Otherwise | **LGTM** (Looks Good To Me) |

Example: C says P1 with `Unverifiable`. G says P2 with no tag. Only G counts, so the finding gives Needs Changes, not Blocked.

Show LGTM with the count of P3 findings: `LGTM · <n> optional (P3)`.

## 7. Fallback when a reviewer fails

Never replace a failed reviewer with another run of the other model and call it a cross review.

**Gemini fails.** `code-reviewer-gemini` reports `GEMINI UNAVAILABLE`:

- The report header says `Claude only` and gives the reason (the first line of its message).
- Every finding is tagged `C`. The verdict rules stay the same.

**Claude fails.** `code-reviewer` returns `REVIEW NOT RUN:`, returns an error, or leaves no valid `claude-findings.json`:

- The report header says `Gemini only` and gives the reason.
- Every finding is tagged `G`. The verdict rules stay the same.

**Both fail.** Give no verdict. The report header says `No review` and gives both reasons. The next action is to fix the cause (for example the ref, the install, or the quota) and run again.

## 8. Output mode 1 - session view (default)

Follow the user's Output Style in their `AGENTS.md`. Show, in this order:

1. **Verdict line first**, with the reviewers: for example `Needs Changes · Claude + Gemini` or `LGTM · 2 optional (P3) · Claude only (Gemini unavailable: quota)`.
2. **Change summary** (4 to 8 lines).
3. **Findings by section**: Spec, Correctness, Impact, Tests & safety, Standards. For each finding: the source tag (`C`, `G`, `C+G`), the ids, the severity, the evidence type (`quoted` or `inferred`), `file:line`, the problem, why, impact, and the fix direction. Mark `UNVERIFIED REFERENCE` where it applies. Tagged findings (Pre-existing, Unverifiable, Question) go last in their section.
4. **Checked and found fine.**
5. **Not checked.**
6. **Next action**: one concrete step.

## 9. Output mode 2 - MR (merge request) draft (only when the user asks)

Write it per `~/workspace/colleague-output-style.md`: the reader's English is a second language.

- No internal tags: no `C`, `G`, `C+G`, no `quoted` or `inferred`, no `UNVERIFIED REFERENCE`. Drop or reword an unverified finding before it goes into the draft.
- Keep the verdict, the severities, and `file:line` for each finding.
- End with this footer line: `Reviewed by Claude Opus 5.5 + Gemini 4 Neon`. When Gemini was unavailable: `Reviewed by Claude Opus 5.5 (Gemini unavailable)`. When Claude was unavailable: `Reviewed by Gemini 4 Neon (Claude unavailable)`. When both failed, there is no MR draft.

This skill only drafts. It never posts to GitLab or GitHub.

## 10. PoC (proof of concept) run log

After each run, append one JSON line to `~/.local/state/cross-review/runs.jsonl`. Never write code or finding text into it.

```bash
mkdir -p "$HOME/.local/state/cross-review"
python3 -I -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])))' '<the record below>' >> "$HOME/.local/state/cross-review/runs.jsonl"
```

Fields of the record:

- `date`: ISO date, for example `2026-12-19`.
- `repo`: the repo basename.
- `models`: `{"claude": "claude-opus-5-5", "gemini": "gemini-4-neon-high"}`, with a model as `null` when that reviewer failed.
- `wall_seconds`: `{"claude": <n>, "gemini": <n>}`. Use the duration the tool reports. For Gemini, use `duration_seconds` from the metadata line. Use `null` when unknown.
- `gemini_tokens`: the tokens from the Gemini metadata line, or `null`.
- `by_source`: `{"C": <n>, "G": <n>, "C+G": <n>}`.
- `by_severity`: `{"P0": <n>, "P1": <n>, "P2": <n>, "P3": <n>}`.
- `unverified`: the count of `UNVERIFIED REFERENCE` findings.
- `verdict`: `Blocked`, `Needs Changes`, `LGTM`, or `null` when both reviewers failed.

## Inside another review skill

Both agents also work under another review skill. Example: the user asks to run `wanchai-review` with Gemini.

1. Run that skill's own steps (its checks, its tests) as it says.
2. Excerpt only its review passes and its finding format. Do not pass its run steps.
3. Pass the excerpt as the brief (pasted text). It wins over `brief.md`.
4. Add that skill's check results to the pack as files (for example `$PACK/checks.txt`).
5. Spawn the two agents as in step 4, then follow that skill's own output format. Use steps 5 to 7 of this skill only when that skill has no merge or verdict rule of its own.
