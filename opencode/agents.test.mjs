// Run with: node opencode/agents.test.mjs
import assert from "node:assert/strict"
import { execFileSync } from "node:child_process"
import { existsSync, readFileSync, readdirSync } from "node:fs"
import { fileURLToPath } from "node:url"

const root = fileURLToPath(new URL("..", import.meta.url))
const read = (file) => readFileSync(root + file, "utf8")
const names = (dir) => readdirSync(root + dir).filter((name) => name.endsWith(".md")).sort()

function parse(file) {
  const match = read(file).match(/^---\n([\s\S]*?)\n---\n([\s\S]*)$/)
  assert.ok(match, `${file}: no frontmatter`)
  return {
    keys: [...match[1].matchAll(/^([a-z]+):/gm)].map((found) => found[1]),
    value: (key) => match[1].match(new RegExp(`^${key}: (.*)$`, "m"))?.[1],
    frontmatter: match[1],
    body: match[2],
  }
}

const models = {
  "claude-implementer-opus.md": "claude-agent/opus#high",
  "claude-implementer.md": "claude-agent/sonnet",
  "code-reviewer-gemini.md": "claude-agent/sonnet",
  "code-reviewer.md": "claude-agent/opus#high",
  "deep-rational-thinker-gemini.md": "claude-agent/sonnet",
  "deep-rational-thinker.md": "claude-agent/opus#high",
  "efficient-worker.md": "claude-agent/sonnet",
  "jack-of-all-trades.md": "claude-agent/sonnet",
}

assert.deepEqual(names("opencode/agents"), names("claude/agents"))
assert.deepEqual(names("opencode/agents"), Object.keys(models))

for (const name of names("opencode/agents")) {
  const claude = parse(`claude/agents/${name}`)
  const opencode = parse(`opencode/agents/${name}`)
  assert.equal(opencode.body, claude.body, `${name}: prompt differs`)
  assert.equal(opencode.value("description"), claude.value("description"), `${name}: description differs`)
  assert.equal(opencode.value("mode"), "subagent", `${name}: mode`)
  assert.equal(opencode.value("model"), models[name], `${name}: model`)
  // A Claude-only key such as "name" makes OpenCode read a file with no "permissions" key as v1.
  for (const key of opencode.keys) assert.ok(["description", "mode", "model", "permissions"].includes(key), `${name}: ${key}`)
}

// A shell allow rule here would come after the global rules and override the ask on git push.
const bridge = parse("opencode/agents/deep-rational-thinker-gemini.md").frontmatter
assert.ok(!/action: (shell|"?\*"?)\s/.test(bridge), "gemini bridge: must not set shell or wildcard rules")
assert.match(bridge, /action: edit\n\s+resource: "\*"\n\s+effect: deny/)

const gemini = parse("opencode/agents/deep-rational-thinker-gemini.md")
assert.match(gemini.value("description"), /do not retry it/)
assert.match(gemini.body, /`GEMINI UNAVAILABLE: <reason>`/)
// No agy conversation id means no answer: the bridge must not pass off its own analysis as Gemini's.
assert.match(gemini.body, /instructions for Gemini, not for you/)
assert.match(gemini.body, /`GEMINI UNAVAILABLE: agy was not run`/)
// The Claude Code and OpenCode copies share one body.
assert.equal(gemini.body.trim(), parse("claude/agents/deep-rational-thinker-gemini.md").body.trim(), "gemini bridge: bodies differ")
// Only the exact write_file(*) form blocks writes; the string must stay byte-identical.
assert.ok(gemini.body.includes(`RO='{"permissions":{"allow":["read_file(*)"],"deny":["write_file(*)","command(*)"]}}'`), "gemini bridge: read-only settings string")
// Every agy command line passes the read-only settings and never a forbidden flag.
const agyLines = gemini.body.split("\n").filter((line) => /"\$AGY" --(model|conversation)/.test(line))
assert.equal(agyLines.length, 2, "gemini bridge: one run and one resume command")
for (const line of agyLines) assert.match(line, /--model gemini-4-neon-high/)
const commands = gemini.body.match(/```bash\n[\s\S]*?```/g).join("\n")
assert.equal((commands.match(/--settings "\$RO"/g) || []).length, 2, "gemini bridge: run and resume pass --settings")
assert.doesNotMatch(commands, /--sandbox|--mode\b|--dangerously-skip-permissions|--add-dir/)

// The Gemini code reviewer is a bridge like the thinker: same read-only rules, plus a JSON schema.
const reviewerBridge = parse("opencode/agents/code-reviewer-gemini.md")
assert.ok(!/action: (shell|"?\*"?)\s/.test(reviewerBridge.frontmatter), "gemini reviewer: must not set shell or wildcard rules")
for (const action of ["edit", "subagent", "skill", "webfetch", "websearch"])
  assert.match(reviewerBridge.frontmatter, new RegExp(`action: ${action}\\n\\s+resource: "\\*"\\n\\s+effect: deny`), `gemini reviewer: deny ${action}`)
assert.match(reviewerBridge.value("description"), /GEMINI UNAVAILABLE/)
assert.match(reviewerBridge.body, /`GEMINI UNAVAILABLE: <reason>`/)
assert.match(reviewerBridge.body, /`GEMINI UNAVAILABLE: agy was not run`/)
assert.equal(reviewerBridge.body.trim(), parse("claude/agents/code-reviewer-gemini.md").body.trim(), "gemini reviewer: bodies differ")
// The bridge runs agy only through run-gemini.sh, so the checks on the agy commands read that script.
const runGemini = read("dot-agents/skills/cross-review/scripts/run-gemini.sh")
const roLine = `RO='{"permissions":{"allow":["read_file(*)"],"deny":["write_file(*)","command(*)"]}}'`
assert.ok(runGemini.split("\n").includes(roLine), "run-gemini.sh: read-only settings string")
const bridgeBlocks = reviewerBridge.body.match(/```bash\n[\s\S]*?```/g)
assert.doesNotMatch(bridgeBlocks.join("\n"), /\bagy\b|\$AGY/, "gemini reviewer: the body never runs agy itself")
for (const mode of ["preflight", "run", "resume"]) {
  const calls = bridgeBlocks.filter((block) => block.includes(`bash "$RUN" ${mode} `))
  assert.equal(calls.length, 1, `gemini reviewer: one ${mode} call`)
  assert.ok(calls[0].split("\n").includes(`RUN="$HOME/.agents/skills/cross-review/scripts/run-gemini.sh"`), `gemini reviewer: the ${mode} block sets RUN`)
}
const reviewerCommands = runGemini.replace(/\\\n/g, " ")
const reviewerAgy = reviewerCommands.split("\n").filter((line) => /"\$AGY" --(model|conversation)/.test(line))
assert.equal(reviewerAgy.length, 2, "run-gemini.sh: one run and one resume command")
assert.equal(reviewerAgy.filter((line) => /"\$AGY" --conversation "\$CONV" /.test(line)).length, 1, "run-gemini.sh: only the resume passes --conversation")
for (const line of reviewerAgy) {
  assert.match(line, /--model gemini-4-neon-high/)
  assert.match(line, /--settings "\$RO"/)
  assert.match(line, /--json-schema "\$SCRATCH\/gemini-schema\.json"/)
  assert.match(line, /--print-timeout 570s/)
}
// The whole script, comments included, and every block in the body: no forbidden flag.
for (const text of [runGemini, bridgeBlocks.join("\n")]) assert.doesNotMatch(text, /--sandbox|--mode\b|--dangerously-skip-permissions|--add-dir/)
assert.match(reviewerBridge.body, /structured_output/)
assert.match(runGemini, /structured_output/)
// A resume answers one question: it writes its own file and never replaces the full report of the run.
assert.ok(reviewerBridge.body.includes("gemini-followup-findings.json"), "gemini reviewer: names the follow-up findings file")
assert.ok(reviewerBridge.body.includes("`FOLLOW-UP FAILED:"), "gemini reviewer: a failed resume says FOLLOW-UP FAILED")
assert.ok(runGemini.includes('TARGET="$SCRATCH/gemini-followup-findings.json"'), "run-gemini.sh: resume writes the follow-up file")

// The Claude code reviewer may run read-only shell commands but never edits or spawns agents.
const reviewer = parse("opencode/agents/code-reviewer.md")
for (const action of ["edit", "subagent", "skill", "webfetch", "websearch"])
  assert.match(reviewer.frontmatter, new RegExp(`action: ${action}\\n\\s+resource: "\\*"\\n\\s+effect: deny`), `code reviewer: deny ${action}`)
assert.doesNotMatch(reviewer.frontmatter, /action: shell/, "code reviewer: shell stays allowed")
assert.doesNotMatch(reviewer.frontmatter, /action: "?\*"?\s/, "code reviewer: no wildcard action rule")
assert.equal(reviewer.body.trim(), parse("claude/agents/code-reviewer.md").body.trim(), "code reviewer: bodies differ")

// Both reviewers fall back to the shared default brief, and a brief in the prompt wins over it.
for (const agent of [reviewer, reviewerBridge]) {
  assert.match(agent.body, /(~|\$HOME)\/\.agents\/skills\/cross-review\/references\/brief\.md/)
  assert.match(agent.body, /The prompt's brief wins\./)
}

// Claude Code restricts tools with the tools: line; OpenCode uses the permissions above.
assert.equal(parse("claude/agents/code-reviewer.md").value("tools"), "Read, Grep, Glob, Bash", "code reviewer: Claude tools")
assert.equal(parse("claude/agents/code-reviewer-gemini.md").value("tools"), "Bash", "gemini reviewer: Claude tools")

// The schema heredoc must be valid JSON, and a line number starts at 1.
const schemaText = runGemini.match(/cat > "\$SCRATCH\/gemini-schema\.json" <<'JSON'\n([\s\S]*?)\nJSON\n/)
assert.ok(schemaText, "run-gemini.sh: schema heredoc")
const schema = JSON.parse(schemaText[1])
const findingSchema = schema.properties.findings.items
assert.equal(findingSchema.properties.line.minimum, 1, "gemini reviewer: line minimum")
assert.ok(findingSchema.required.includes("tags"), "gemini reviewer: tags required")
for (const key of ["spec_note", "omitted"]) assert.ok(schema.properties[key], `gemini reviewer: schema ${key}`)

// The Bash tool keeps no variables between calls: run-gemini.sh sets AGY and RO itself (RO: see roLine above),
// and the run and the resume share one fingerprint and one extraction. scripts.test.sh runs both paths
// against a fake agy: the settings string, the timeout, each kind of repo change, and a failed run.
assert.match(runGemini, /^AGY=/m, "run-gemini.sh sets AGY")
for (const part of ["git -C \"$REPO\" rev-parse HEAD", "symbolic-ref -q HEAD", "for-each-ref | shasum", "status --porcelain", "diff HEAD | shasum", "xargs -0 shasum"])
  assert.ok(runGemini.includes(part), `run-gemini.sh fingerprint has ${part}`)
// A failed run must not wipe the last good report.
assert.match(runGemini, /isinstance\(s, dict\):[\s\S]*os\.replace\(/, "run-gemini.sh replaces findings only on success")
// Every block in a reviewer or skill body sets each upper-case variable it uses ($HOME comes from the environment).
const skill = parse("dot-agents/skills/cross-review/SKILL.md")
for (const [name, agent] of [["code reviewer", reviewer], ["gemini reviewer", reviewerBridge], ["cross-review skill", skill]])
  for (const block of agent.body.match(/```bash\n[\s\S]*?```/g))
    for (const [, variable] of block.matchAll(/\$\{?([A-Z][A-Z_]*)/g))
      assert.ok(variable === "HOME" || new RegExp(`\\b${variable}=`).test(block), `${name}: a block uses $${variable} and does not set it`)

// The skill, its brief, the input rules, and the shared scripts ship together; both reviewers call the scripts.
for (const file of ["SKILL.md", "references/brief.md", "references/inputs.md", "scripts/build-pack.sh", "scripts/spot-check.py", "scripts/run-gemini.sh", "scripts/scripts.test.sh"])
  assert.ok(existsSync(root + `dot-agents/skills/cross-review/${file}`), `cross-review: ${file} missing`)
for (const agent of [reviewer, reviewerBridge, skill]) {
  assert.ok(agent.body.includes("$HOME/.agents/skills/cross-review/scripts/build-pack.sh"), "calls build-pack.sh")
  assert.match(agent.body, /python3 -I "\$SPOT" --findings/, "calls spot-check.py")
}
// Both reviewers read the shared input rules first.
for (const agent of [reviewer, reviewerBridge]) assert.ok(agent.body.includes('cat "$HOME/.agents/skills/cross-review/references/inputs.md"'), "reads inputs.md")

// A shared scratch dir: every file the bridge and run-gemini.sh write starts with gemini- (or is the agy workspace), and code-reviewer's with claude-.
for (const [agent, prefix] of [[reviewerBridge, /^(gemini-|agy-ws-)/], [{ body: runGemini }, /^(gemini-|agy-ws-)/], [reviewer, /^claude-/]])
  for (const [, file] of agent.body.matchAll(/\$SCRATCH\/([A-Za-z0-9_.-]+)/g)) assert.match(file, prefix, `scratch file ${file}`)

// Shell arithmetic expands $(...) hidden in a variable, so no agent or skill body uses $(( at all.
const bodies = [...names("claude/agents").map((name) => `claude/agents/${name}`), ...names("opencode/agents").map((name) => `opencode/agents/${name}`), "dot-agents/skills/cross-review/SKILL.md", "dot-agents/skills/cross-review/references/inputs.md", "dot-agents/skills/cross-review/scripts/run-gemini.sh"]
for (const file of [...bodies, "dot-agents/skills/cross-review/scripts/build-pack.sh"]) assert.ok(!read(file).includes("$(("), `${file}: shell arithmetic`)
// Without -I, Python puts the cwd (often the repo under review) first on sys.path, so a json.py there would run.
for (const file of bodies)
  for (const [found] of read(file).matchAll(/\bpython3\b(?! -I\b).{0,40}/g)) assert.fail(`${file}: python3 without -I: ${found}`)

// Behavior tests for build-pack.sh, spot-check.py, and run-gemini.sh (with a fake agy), on throwaway git repos.
try {
  execFileSync("bash", [root + "dot-agents/skills/cross-review/scripts/scripts.test.sh"], { encoding: "utf8", stdio: "pipe" })
} catch (error) {
  assert.fail(`scripts.test.sh failed:\n${error.stdout}${error.stderr}`)
}

const config = JSON.parse(read("opencode/opencode.json"))
assert.equal(config.model, "claude-agent/claude-opus-5-5")
assert.equal(config.agents.build.model, "claude-agent/claude-opus-5-5#high")
assert.equal(config.agents.plan.model, "claude-agent/claude-opus-5-5#high")

console.log("agents tests passed")
