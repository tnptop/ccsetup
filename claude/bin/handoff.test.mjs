// Run with: node claude/bin/handoff.test.mjs
// Uses a throwaway HOME, fixture transcripts and a git sandbox (bare "origin", a clone, a worktree).
// Never touches the real HOME, the real git config or a real repo.
import assert from "node:assert/strict"
import { execFileSync, spawnSync } from "node:child_process"
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, utimesSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import path from "node:path"
import { fileURLToPath } from "node:url"

const here = path.dirname(fileURLToPath(import.meta.url))
const hooks = path.join(here, "..", "hooks")
const tmp = realpathSync(mkdtempSync(path.join(tmpdir(), "handoff-")))
const home = path.join(tmp, "home")
const done = path.join(home, ".claude", "handoff", "done")
process.on("exit", () => rmSync(tmp, { recursive: true, force: true }))

// The tools as install.sh lays them out.
for (const [from, to] of [["push", ".local/bin/push"], ["next", ".local/bin/next"], ["handoff.mjs", ".claude/bin/handoff.mjs"]]) {
  mkdirSync(path.dirname(path.join(home, to)), { recursive: true })
  copyFileSync(path.join(here, from), path.join(home, to))
}

const baseEnv = {
  ...process.env,
  HOME: home,
  USERPROFILE: home,
  SHELL: "/bin/sh",
  GIT_CONFIG_GLOBAL: path.join(tmp, "gitconfig"),
  GIT_CONFIG_NOSYSTEM: "1",
  CCSETUP_HOOKS_DIR: hooks,
}
for (const name of ["CLAUDE_CONFIG_DIR", "CLAUDE_CODE_SESSION_ID", "CLAUDE_PID"]) delete baseEnv[name]

// --- git sandbox ---
const git = (cwd, ...args) => execFileSync("git", args, { cwd, env: baseEnv, encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] }).trim()
const clone = path.join(tmp, "clone")
const worktree = path.join(tmp, "clone-wt")
git(tmp, "init", "-q", "--bare", "-b", "main", "origin.git")
git(tmp, "clone", "-q", "origin.git", "clone")
git(clone, "config", "user.email", "me@example.com")
git(clone, "config", "user.name", "me")
git(clone, "commit", "-q", "--allow-empty", "-m", "init")
git(clone, "push", "-q", "origin", "HEAD:main")
for (const branch of ["feat/parked", "feat/wt", "feat/a"]) {
  git(clone, "checkout", "-q", "-b", branch, "main")
  git(clone, "commit", "-q", "--allow-empty", "-m", branch)
}
git(clone, "worktree", "add", "-q", worktree, "feat/wt")
const onOrigin = (branch) => git(tmp, "--git-dir", "origin.git", "branch", "--list", branch) !== ""
// The gate's cd path takes POSIX paths only, so on Windows C:\x\y becomes /c/x/y.
const posix = (p) => (process.platform === "win32" ? p.replace(/^([A-Za-z]):/, (_, d) => `/${d.toLowerCase()}`).replaceAll("\\", "/") : p)

// --- fixture transcripts ---
const slug = (dir) => dir.replace(/[^A-Za-z0-9]/g, "-")
let count = 0
const user = (text, extra = {}) => ({ type: "user", isSidechain: false, message: { role: "user", content: text }, ...extra })
const assistant = (text, extra = {}) => ({
  type: "assistant", isSidechain: false, uuid: `uuid-${++count}`, cwd: clone,
  message: { id: `msg-${count}`, role: "assistant", content: [{ type: "text", text }] }, ...extra,
})
function transcript(dir, id, lines, { root = ".claude", ageMinutes = 0 } = {}) {
  const file = path.join(home, root, "projects", slug(dir), `${id}.jsonl`)
  mkdirSync(path.dirname(file), { recursive: true })
  writeFileSync(file, lines.map((line) => JSON.stringify(line)).join("\n") + "\n")
  const time = Date.now() / 1000 - ageMinutes * 60
  utimesSync(file, time, time)
  return file
}
const clearSessions = () => [".claude", ".claude-personal"].forEach((root) => rmSync(path.join(home, root, "projects"), { recursive: true, force: true }))

function run(mode, args = [], { cwd = clone, env = {} } = {}) {
  const result = spawnSync(process.execPath, [path.join(here, "handoff.mjs"), mode, ...args], { cwd, env: { ...baseEnv, ...env }, encoding: "utf8" })
  return { code: result.status, out: result.stdout + result.stderr }
}
// One fresh session with this last reply, then run the tool.
function reply(text, mode, args, options = {}) {
  clearSessions()
  transcript(clone, "s1", [user("do it"), assistant(text, options.entry)])
  return run(mode, args, options)
}
function picks(result, command) {
  assert.ok(result.out.startsWith(`would run: ${command}\n`), `want ${command}, got:\n${result.out}`)
  assert.equal(result.code, 0, result.out)
}
function refuses(result, pattern) {
  assert.match(result.out, pattern)
  assert.equal(result.code, 1, result.out)
}

let passed = 0
function test(name, body) {
  try {
    body()
  } catch (error) {
    console.error(`FAIL ${name}`)
    throw error
  }
  console.log(`PASS ${++passed} ${name}`)
}

const cdA = `cd ${posix(clone)} && git push -u origin feat/a`
const cdWt = `cd ${posix(worktree)} && git push -u origin feat/wt`

// Reply shapes
test("push: inline span with ! prefix", () => picks(reply(`Run \`! ${cdA}\` now.`, "push", ["-n"]), cdA))
test("push: plain fenced block", () => picks(reply(`Push command:\n\n\`\`\`bash\n${cdA}\n\`\`\`\n`, "push", ["-n"]), cdA))
test("push: inline code in a numbered list item", () => picks(reply(`1. Check the diff.\n2. Push: \`${cdA}\`\n`, "push", ["-n"]), cdA))
test("push: fenced block inside a list item", () => picks(reply(`1. Push:\n\n   \`\`\`sh\n   ${cdA}\n   \`\`\`\n`, "push", ["-n"]), cdA))
test("a prose `!` prefix is not a command", () => refuses(reply("Type it with the `!` prefix.", "next", ["-n"]), /no command in the last reply/))
test("a prose `!` prefix does not count as a second command", () =>
  picks(reply("Type it with the `!` prefix: `! git status`.", "next", ["-n"]), "git status"))
test("a fence that never closes is ignored", () => refuses(reply(`\`\`\`bash\n${cdA}`, "push", ["-n"]), /no push/))
test("\\| in a table cell is read as |", () => picks(reply("| a | b |\n|---|---|\n| x | `git log \\| cat` |", "next", ["-n"]), "git log | cat"))

// push: picking
test("push: none", () => refuses(reply("Done. `git status` is clean.", "push"), /^no push in the last reply/))
test("push: other shapes are not candidates", () =>
  refuses(reply(`\`${cdA} && ls\` \`git push\` \`git push --force origin feat/a\` \`git push origin a:b\``, "push"), /no push/))
test("push: the same command twice is one", () => picks(reply(`\`${cdA}\` and \`! ${cdA}\``, "push", ["-n"]), cdA))
test("push: two are listed, nothing runs", () => {
  refuses(reply(`\`${cdA}\`\n\`${cdWt}\``, "push"), /2 commands.*push N\n {2}1\. cd .*feat\/a\n {2}2\. cd .*feat\/wt/)
  assert.ok(!onOrigin("feat/a") && !onOrigin("feat/wt"))
})
test("push N picks", () => picks(reply(`\`${cdA}\`\n\`${cdWt}\``, "push", ["2", "-n"]), cdWt))
test("push N out of range", () => refuses(reply(`\`${cdA}\``, "push", ["2"]), /no item 2/))
test("bad argument", () => assert.equal(reply(`\`${cdA}\``, "push", ["--force"]).code, 2))

// push: the worktree
test("push without cd: the worktree of the branch", () => picks(reply("`git push -u origin feat/wt`", "push", ["-n"]), cdWt))
test("push without cd: branch in no worktree", () => refuses(reply("`git push origin feat/parked`", "push", ["-n"]), /not checked out in any worktree/))
test("push without cd: reply folder gone", () =>
  refuses(reply("`git push origin feat/a`", "push", ["-n"], { entry: { cwd: path.join(tmp, "gone") } }), /folder of the reply is missing/))

// next: picking
test("next: one ! command among others is listed first, nothing runs, N picks from that order", () => {
  refuses(reply("See `git log` and `git diff`. Run `! touch bang-file`.", "next"), /next N\n {2}1\. ! touch bang-file\n {2}2\. git log\n {2}3\. git diff\n$/)
  assert.ok(!existsSync(path.join(clone, "bang-file")))
  picks(run("next", ["1", "-n"]), "touch bang-file")
  picks(run("next", ["2", "-n"]), "git log")
})
test("next: one ! command and spans that cannot run", () => {
  assert.equal(reply("I changed `foo.ts` and `main`. Run `! touch bang-file`.", "next").code, 0)
  assert.ok(existsSync(path.join(clone, "bang-file")))
})
test("next: the only candidate", () => picks(reply("I changed `foo.ts`, `main` and `someFn()`. Check with `git status`.", "next", ["-n"]), "git status"))
test("next: several are listed, N picks", () => {
  refuses(reply("`git log` or `git diff`", "next"), /next N\n {2}1\. git log\n {2}2\. git diff/)
  picks(run("next", ["2", "-n"]), "git diff")
})
test("next: two ! commands are listed", () => refuses(reply("`! git log` then `! git diff`", "next"), /1\. ! git log\n {2}2\. ! git diff/))
test("next: a push is never a candidate", () => refuses(reply(`\`! ${cdA}\` \`git push && ls\``, "next"), /no command/))
test("next: env assignment before the command", () => {
  picks(reply("`S=/tmp/x; git status`", "next", ["-n"]), "S=/tmp/x; git status")
  picks(reply('`A="x y" b=1 git status`', "next", ["-n"]), 'A="x y" b=1 git status')
  refuses(reply("Set `FOO=1` first.", "next", ["-n"]), /no command/)
})
test("next: one word counts only as a path", () => {
  writeFileSync(path.join(clone, "run.sh"), "#!/bin/sh\necho ran\n", { mode: 0o755 })
  refuses(reply("Uses `git`.", "next", ["-n"]), /no command/)
  picks(reply("Run `./run.sh`.", "next", ["-n"]), "./run.sh")
  const elsewhere = `cd ${posix(clone)} && ./run.sh`
  picks(reply(`Run \`${elsewhere}\`.`, "next", ["-n"], { entry: { cwd: tmp } }), elsewhere)
})
if (process.platform !== "win32") {
  test("next: the path of a document is not a command", () => {
    mkdirSync(path.join(clone, "docs"), { recursive: true })
    writeFileSync(path.join(clone, "docs", "notes.md"), "notes\n")
    picks(reply("I changed `docs/notes.md`. Check with `git status`.", "next", ["-n"]), "git status")
  })
}
test("next: a fenced block of several lines is one command", () => {
  const result = reply("```bash\necho one\necho two\n```", "next")
  assert.deepEqual(result, { code: 0, out: "+ echo one\necho two\none\ntwo\n" })
})
test("a fenced block with several ! lines is several commands", () => {
  refuses(reply("```\n! touch fence-a\n! touch fence-b\n```", "next"), /next N\n {2}1\. ! touch fence-a\n {2}2\. ! touch fence-b\n$/)
  assert.ok(!existsSync(path.join(clone, "fence-a")) && !existsSync(path.join(clone, "fence-b")))
  picks(run("next", ["2", "-n"]), "touch fence-b")
  picks(reply(`\`\`\`\n! ${cdA}\n! git status\n\`\`\``, "push", ["-n"]), cdA)
  picks(reply("```\n! echo one\necho two\n```", "next", ["-n"]), "echo one\necho two")
  picks(reply("```\ngit fetch\n! git diff --quiet\n```", "next", ["-n"]), "git fetch\n! git diff --quiet")
})
test("next: push and next themselves are not candidates, also when installed on PATH", () => {
  const env = { PATH: [path.join(home, ".local", "bin"), process.env.PATH].join(path.delimiter) }
  const text = "Run `! echo hi`. Type `! next 2`, `push -n` or `~/.local/bin/next -n`. Expect `next works`."
  picks(reply(text, "next", ["-n"], { env }), "echo hi")
  picks(reply("Run `npx next build`.", "next", ["-n"], { env }), "npx next build")
})

// The last reply
test("side chains and tool calls are skipped, blocks of one message are joined", () => {
  clearSessions()
  const first = assistant("Run `! git status`.")
  const second = assistant("Then tell me.")
  second.message.id = first.message.id
  const tool = assistant("")
  tool.message.content = [{ type: "tool_use", name: "Bash", input: { command: "git log" } }]
  transcript(clone, "s1", [assistant("Old: `! git diff`."), first, second, tool, assistant("`! git log`", { isSidechain: true })])
  picks(run("next", ["-n"]), "git status")
})
test("no reply yet", () => {
  clearSessions()
  transcript(clone, "s1", [user("hello")])
  refuses(run("next"), /no reply/)
})

// Finding the session
test("CLAUDE_CODE_SESSION_ID picks the session, also with two active", () => {
  clearSessions()
  transcript(clone, "s1", [assistant("`! git status`")])
  transcript(tmp, "s2", [assistant("`! git log`")])
  transcript(clone, "s3", [assistant("`! git diff`")])
  picks(run("next", ["-n"], { env: { CLAUDE_CODE_SESSION_ID: "s2" } }), "git log")
  refuses(run("next", ["-n"], { env: { CLAUDE_CODE_SESSION_ID: "nope" } }), /no transcript found for session nope/)
})
test("two active sessions: refuse and list them", () => {
  clearSessions()
  transcript(clone, "s1", [user("<system-reminder>x</system-reminder>\nfix the  login page"), assistant("`! git status`")])
  transcript(clone, "s2", [user("y".repeat(80)), assistant("`! git log`")], { root: ".claude-personal", ageMinutes: 5 })
  const result = run("next", ["-n"])
  refuses(result, /2 sessions here/)
  assert.match(result.out, /s1 {2}fix the login page\n/)
  assert.match(result.out, /s2 {2}y{60}\n/)
})
test("an older session does not count: the newest wins", () => {
  clearSessions()
  transcript(clone, "s1", [assistant("`! git status`")], { ageMinutes: 30 })
  transcript(clone, "s2", [assistant("`! git log`")], { ageMinutes: 20, root: ".claude-personal" })
  picks(run("next", ["-n"]), "git log")
})
const SUBAGENT = "You are a subagent spawned by another session.\nContext: x"
const blocks = (...texts) => user(texts.map((text) => ({ type: "text", text })))
test("a newer subagent transcript is skipped, in each prompt shape", () => {
  const shapes = [
    user(SUBAGENT),
    blocks(SUBAGENT),
    blocks(`<system-reminder>\nx\n</system-reminder>\n${SUBAGENT}`),
    blocks("<system-reminder>x</system-reminder>", SUBAGENT),
  ]
  for (const age of [2, 60]) {
    clearSessions()
    transcript(clone, "parent", [user("fix it"), assistant("`! git status`")], { ageMinutes: age })
    shapes.forEach((prompt, i) => transcript(clone, `sub${i}`, [user("meta", { isMeta: true }), prompt, assistant("`! git log`")], { ageMinutes: age - 1 }))
    picks(run("next", ["-n"]), "git status")
  }
  picks(run("next", ["-n"], { env: { CLAUDE_CODE_SESSION_ID: "sub0" } }), "git log")
})
test("two active sessions beside a subagent: refuse, without the subagent in the list", () => {
  clearSessions()
  transcript(clone, "s1", [user("one"), assistant("`! git status`")])
  transcript(clone, "s2", [user(`Why does it say "${SUBAGENT}"?`), assistant("`! git log`")])
  transcript(clone, "sub", [user(SUBAGENT), assistant("`! git diff`")])
  const result = run("next", ["-n"])
  refuses(result, /2 sessions here/)
  assert.doesNotMatch(result.out, /^ {2}sub /m)
})
test("only subagent transcripts: no session", () => {
  clearSessions()
  transcript(clone, "sub", [user(SUBAGENT), assistant("`! git log`")])
  refuses(run("next", ["-n"]), /no session transcript/)
})
test("a transcript longer than one read, with multi-byte text", () => {
  clearSessions()
  const long = `x${"é".repeat(400_000)}`
  transcript(clone, "parent", [user(long), assistant(`${long}\n\n\`! echo é\``)], { ageMinutes: 2 })
  transcript(clone, "sub", [user(long, { isMeta: true }), user(SUBAGENT), assistant("`! git log`")])
  picks(run("next", ["-n"]), "echo é")
})
test("from a linked worktree: the session of the main checkout", () => {
  clearSessions()
  transcript(clone, "s1", [assistant("`! git status`")])
  picks(run("next", ["-n"], { cwd: worktree }), "git status")
})
test("no session", () => {
  clearSessions()
  refuses(run("next"), /no session transcript/)
})

// Running
test("--dry-run runs and records nothing", () => {
  const before = existsSync(done) ? readFileSync(done, "utf8") : ""
  picks(reply("`! touch dry-file`", "next", ["--dry-run"]), "touch dry-file")
  assert.ok(!existsSync(path.join(clone, "dry-file")))
  assert.equal(existsSync(done) ? readFileSync(done, "utf8") : "", before)
})
test("push runs once per reply", () => {
  const result = reply(`\`! ${cdA}\``, "push")
  assert.equal(result.code, 0, result.out)
  assert.ok(result.out.startsWith(`+ ${cdA}\n`))
  assert.ok(onOrigin("feat/a"))
  refuses(run("push"), /already ran for this reply/)
  refuses(run("push", ["-n"]), /already ran for this reply: yes/)
})
test("the same command in a new reply runs again", () => assert.equal(reply(`\`! ${cdA}\``, "push").code, 0))
test("a failed command keeps its exit code and can run again", () => {
  assert.equal(reply("`! test -e ready-file`", "next").code, 1)
  writeFileSync(path.join(clone, "ready-file"), "")
  assert.equal(run("next").code, 0)
  refuses(run("next"), /already ran/)
  assert.equal(reply('`! sh -c "exit 7"`', "next").code, 7)
})

// Guardrails
test("a push to main is refused", () => {
  const before = git(tmp, "--git-dir", "origin.git", "rev-parse", "main")
  refuses(reply(`\`! cd ${posix(clone)} && git push origin main\``, "push"), /BLOCKED: 'main' is a default branch/)
  refuses(run("push", ["-n"]), /guardrails: BLOCKED/)
  assert.equal(git(tmp, "--git-dir", "origin.git", "rev-parse", "main"), before)
})
test("a blocked git command is refused", () => refuses(reply("`! git branch -D feat/parked`", "next"), /BLOCKED/))
test("next does not run next", () => {
  const env = { PATH: `${path.join(home, ".local", "bin")}${path.delimiter}${process.env.PATH}` }
  refuses(reply("`! next 2`", "next", [], { env }), /no command/)
  refuses(reply("`! bash ~/.local/bin/next 2`", "next", [], { env }), /tools for the user/)
})
test("missing guardrail scripts refuse", () =>
  refuses(reply("`! git status`", "next", [], { env: { CCSETUP_HOOKS_DIR: path.join(tmp, "none") } }), /script is missing/))
test("a failing guardrail script refuses", () => {
  const dir = path.join(tmp, "failing")
  mkdirSync(dir)
  writeFileSync(path.join(dir, "block-dangerous-git.sh"), "#!/bin/sh\nexit 1\n")
  refuses(reply("`! git status`", "next", [], { env: { CCSETUP_HOOKS_DIR: dir } }), /failed \(exit code 1\)/)
})

// The wrappers, with the guardrails in the OpenCode folder only
test("the installed wrappers run the tool", () => {
  const guardrails = path.join(home, ".config", "opencode", "guardrails")
  mkdirSync(guardrails, { recursive: true })
  for (const name of ["block-dangerous-git.sh", "push-gate.sh"]) copyFileSync(path.join(hooks, name), path.join(guardrails, name))
  const env = { ...baseEnv }
  delete env.CCSETUP_HOOKS_DIR
  clearSessions()
  transcript(clone, "s1", [assistant(`\`! git status\` \`${cdWt}\``)])
  const wrapper = (name) => spawnSync("bash", [path.join(home, ".local", "bin", name), "-n"], { cwd: clone, env, encoding: "utf8" }).stdout
  assert.match(wrapper("next"), /^would run: git status\n[^]*guardrails: ok/)
  assert.match(wrapper("push"), /^would run: cd .*feat\/wt\n[^]*guardrails: ok/)
})

console.log(`${passed} handoff tests passed`)
