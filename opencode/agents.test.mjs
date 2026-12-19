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
assert.ok(reviewerBridge.body.includes(`RO='{"permissions":{"allow":["read_file(*)"],"deny":["write_file(*)","command(*)"]}}'`), "gemini reviewer: read-only settings string")
const reviewerCommands = reviewerBridge.body.match(/```bash\n[\s\S]*?```/g).join("\n").replace(/\\\n/g, " ")
const reviewerAgy = reviewerCommands.split("\n").filter((line) => /"\$AGY" --(model|conversation)/.test(line))
assert.equal(reviewerAgy.length, 2, "gemini reviewer: one run and one resume command")
for (const line of reviewerAgy) {
  assert.match(line, /--model gemini-4-neon-high/)
  assert.match(line, /--settings "\$RO"/)
  assert.match(line, /--json-schema "\$SCRATCH\/gemini-schema\.json"/)
}
assert.doesNotMatch(reviewerCommands, /--sandbox|--mode\b|--dangerously-skip-permissions|--add-dir/)
assert.match(reviewerBridge.body, /structured_output/)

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
const schemaText = reviewerBridge.body.match(/cat > "\$SCRATCH\/gemini-schema\.json" <<'JSON'\n([\s\S]*?)\nJSON\n/)
assert.ok(schemaText, "gemini reviewer: schema heredoc")
const schema = JSON.parse(schemaText[1])
const findingSchema = schema.properties.findings.items
assert.equal(findingSchema.properties.line.minimum, 1, "gemini reviewer: line minimum")
assert.ok(findingSchema.required.includes("tags"), "gemini reviewer: tags required")
for (const key of ["spec_note", "omitted"]) assert.ok(schema.properties[key], `gemini reviewer: schema ${key}`)

// The Bash tool keeps no variables between calls: every block that runs agy sets AGY, and both check content.
const agyBlocks = reviewerBridge.body.match(/```bash\n[\s\S]*?```/g).filter((block) => /"\$AGY" --(model|conversation)/.test(block))
assert.equal(agyBlocks.length, 2, "gemini reviewer: run and resume blocks")
const roLine = `RO='{"permissions":{"allow":["read_file(*)"],"deny":["write_file(*)","command(*)"]}}'`
for (const [index, block] of agyBlocks.entries()) {
  const name = `gemini reviewer: ${index === 0 ? "run" : "resume"} block`
  assert.match(block, /^AGY=/m, `${name} sets AGY`)
  assert.ok(block.split("\n").includes(roLine), `${name} sets RO`)
  assert.match(block.replace(/\\\n/g, " "), /"\$AGY" --[^\n]*--settings "\$RO"/, `${name} passes --settings "$RO"`)
  assert.match(block, /--print-timeout 570s/, `${name} print timeout`)
  for (const part of ["git -C \"$REPO\" rev-parse HEAD", "symbolic-ref -q HEAD", "for-each-ref | shasum", "status --porcelain", "diff HEAD | shasum", "xargs -0 shasum"])
    assert.ok(block.includes(part), `${name} fingerprint has ${part}`)
  // A failed run must not wipe the last good report.
  assert.match(block, /isinstance\(s, dict\):[\s\S]*os\.replace\(/, `${name} replaces findings only on success`)
}

// The skill, its brief, and the shared pack script ship together; both reviewers call the script.
for (const file of ["SKILL.md", "references/brief.md", "scripts/build-pack.sh", "scripts/spot-check.py", "scripts/scripts.test.sh"])
  assert.ok(existsSync(root + `dot-agents/skills/cross-review/${file}`), `cross-review: ${file} missing`)
for (const agent of [reviewer, reviewerBridge, parse("dot-agents/skills/cross-review/SKILL.md")]) {
  assert.ok(agent.body.includes("$HOME/.agents/skills/cross-review/scripts/build-pack.sh"), "calls build-pack.sh")
  assert.match(agent.body, /python3 -I "\$SPOT" --findings/, "calls spot-check.py")
}

// A shared scratch dir: every file the bridge writes starts with gemini- (or is the agy workspace), and code-reviewer's with claude-.
for (const [agent, prefix] of [[reviewerBridge, /^(gemini-|agy-ws-)/], [reviewer, /^claude-/]])
  for (const [, file] of agent.body.matchAll(/\$SCRATCH\/([A-Za-z0-9_.-]+)/g)) assert.match(file, prefix, `scratch file ${file}`)

// Shell arithmetic expands $(...) hidden in a variable, so no agent or skill body uses $(( at all.
const bodies = [...names("claude/agents").map((name) => `claude/agents/${name}`), ...names("opencode/agents").map((name) => `opencode/agents/${name}`), "dot-agents/skills/cross-review/SKILL.md"]
for (const file of [...bodies, "dot-agents/skills/cross-review/scripts/build-pack.sh"]) assert.ok(!read(file).includes("$(("), `${file}: shell arithmetic`)
// Without -I, Python puts the cwd (often the repo under review) first on sys.path, so a json.py there would run.
for (const file of bodies)
  for (const [found] of read(file).matchAll(/\bpython3\b(?! -I\b).{0,40}/g)) assert.fail(`${file}: python3 without -I: ${found}`)

// Behavior tests for build-pack.sh and spot-check.py, on a throwaway git repo.
try {
  execFileSync("bash", [root + "dot-agents/skills/cross-review/scripts/scripts.test.sh"], { encoding: "utf8", stdio: "pipe" })
} catch (error) {
  assert.fail(`scripts.test.sh failed:\n${error.stdout}${error.stderr}`)
}

const config = JSON.parse(read("opencode/opencode.json"))
assert.equal(config.model, "claude-agent/opus")
assert.equal(config.agents.build.model, "claude-agent/opus#high")
assert.equal(config.agents.plan.model, "claude-agent/opus#high")

console.log("agents tests passed")
