// push / next: run the command the agent handed over in its last reply. No model is involved.
// Usage: push [N] [-n|--dry-run]   next [N] [-n|--dry-run]   (wrappers: claude/bin/push, claude/bin/next)
// Test: node claude/bin/handoff.test.mjs
// What runs is a code span of that reply, never joined or written here. The one addition: a push
// without a cd gets "cd <the worktree that has the branch> && " in front.
// The user runs these. push-gate.sh blocks them in an agent's shell.
import { execFileSync, spawnSync } from "node:child_process"
import { createHash } from "node:crypto"
import { accessSync, appendFileSync, closeSync, constants, existsSync, mkdirSync, openSync, readdirSync, readFileSync, readSync, realpathSync, statSync, writeSync } from "node:fs"
import os from "node:os"
import path from "node:path"
import { StringDecoder } from "node:string_decoder"

const HOME = os.homedir()
const WINDOWS = process.platform === "win32"
const FRESH_MS = 10 * 60_000 // knob: two transcripts changed this recently = cannot tell which session is meant
// OpenCode keeps the transcript of a subagent beside its parent's. Only the first prompt tells them apart.
const SUBAGENT_PROMPT = "You are a subagent spawned by another session."
const GUARD_TIMEOUT_MS = 30_000
const GUARD_SCRIPTS = ["block-dangerous-git.sh", "push-gate.sh"]
// CCSETUP_HOOKS_DIR: another guardrail folder, for the tests.
const GUARD_DIRS = process.env.CCSETUP_HOOKS_DIR
  ? [process.env.CCSETUP_HOOKS_DIR]
  : [path.join(HOME, ".claude", "hooks"), path.join(HOME, ".config", "opencode", "guardrails")]
const DONE = path.join(HOME, ".claude", "handoff", "done")
// A `!` shell of a background service may not have Homebrew on PATH, and the guardrails need jq.
const GUARD_PATH = [process.env.PATH, "/opt/homebrew/bin", "/usr/local/bin"].filter(Boolean).join(path.delimiter)

// ALLOW in claude/hooks/push-gate.sh, without --dry-run, 2>&1 and | tail. Groups: cd path, branch.
const PUSH = /^(?:cd ([A-Za-z0-9_./~@+-]+) && )?git push(?: (?:-u|--set-upstream|--force-with-lease))* origin ([A-Za-z0-9][A-Za-z0-9._/-]*)$/
const PUSHISH = /^(cd \S+ && )?git push\b/
const BUILTINS = new Set(["cd", "for", "if", "while", "export", "source", ".", "echo", "printf", "test", "["])
const CD_PREFIX = /^cd\s+(\S+)\s+&&\s+/
// NAME=value, the value quoted, $(...) or plain, then a space, a newline, ";" or "&&".
const ENV_PREFIX = /^[A-Za-z_]\w*=(?:"(?:\\[^]|[^"\\])*"|'[^']*'|\$\([^()]*\)|[^\s;&|"'])*(?:\s*(?:;|&&)\s*|\s+|$)/

class Stop extends Error {
  constructor(message, code = 1) {
    super(message)
    this.code = code
  }
}

const say = (text) => writeSync(1, `${text}\n`)
const isFile = (file) => statSync(file, { throwIfNoEntry: false })?.isFile() ?? false
const isDir = (dir) => statSync(dir, { throwIfNoEntry: false })?.isDirectory() ?? false
const expandHome = (p) => p.replace(/^(?:~|\$HOME|\$\{HOME\})(?=\/|$)/, () => HOME)
// The gate's cd path takes POSIX paths only, so on Windows C:/x/y becomes /c/x/y.
const posix = (p) => (WINDOWS ? p.replace(/^([A-Za-z]):/, (_, d) => `/${d.toLowerCase()}`).replaceAll("\\", "/") : p)

function git(dir, ...args) {
  try {
    return execFileSync("git", ["-C", dir, ...args], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] })
  } catch {
    return undefined
  }
}

// --- the session transcript ---

function transcriptRoots() {
  const dirs = [process.env.CLAUDE_CONFIG_DIR, path.join(HOME, ".claude"), path.join(HOME, ".claude-personal")]
  const roots = dirs.filter(Boolean).map((dir) => path.join(dir, "projects")).filter(isDir)
  return [...new Set(roots.map((root) => realpathSync(root)))]
}

// The main checkout (plus the same subfolder) for a linked worktree, else dir. Same as project_root in anchor-lib.sh.
function projectRoot(dir) {
  const out = git(dir, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", "--show-prefix")
  const [gitDir, commonDir, prefix = ""] = (out ?? "").split("\n")
  if (!gitDir || !commonDir || gitDir === commonDir) return dir
  const root = path.basename(commonDir) === ".git" ? path.dirname(commonDir) : commonDir
  return path.join(root, prefix).replace(/[\\/]$/, "")
}

const slug = (dir) => dir.replace(/[^A-Za-z0-9]/g, "-")

function newestFirst(files) {
  return files.map((file) => ({ file, mtime: statSync(file).mtimeMs })).sort((a, b) => b.mtime - a.mtime)
}

function findTranscript() {
  const roots = transcriptRoots()
  const id = process.env.CLAUDE_CODE_SESSION_ID
  if (id) {
    const files = roots.flatMap((root) => readdirSync(root).map((dir) => path.join(root, dir, `${path.basename(id)}.jsonl`))).filter(isFile)
    if (!files.length) throw new Stop(`no transcript found for session ${id}`)
    return newestFirst(files)[0].file
  }
  const cwd = process.cwd()
  const slugs = [...new Set([slug(cwd), slug(projectRoot(cwd))])]
  const dirs = roots.flatMap((root) => slugs.map((name) => path.join(root, name))).filter(isDir)
  const found = newestFirst(dirs.flatMap((dir) => readdirSync(dir).filter((f) => f.endsWith(".jsonl")).map((f) => path.join(dir, f))))
  const isSession = ({ file }) => !firstPrompt(file).startsWith(SUBAGENT_PROMPT)
  const fresh = found.filter(({ mtime }) => Date.now() - mtime < FRESH_MS).filter(isSession)
  if (fresh.length > 1) {
    const lines = fresh.map(({ file }) => `  ${path.basename(file, ".jsonl")}  ${firstPrompt(file).slice(0, 60)}`)
    throw new Stop(`${fresh.length} sessions here were active in the last 10 minutes. Cannot tell which one you mean:\n${lines.join("\n")}`)
  }
  const newest = fresh[0] ?? found.find(isSession)
  if (!newest) throw new Stop(`no session transcript found for ${cwd}`)
  return newest.file
}

// Reads in chunks, so a caller that stops early does not read the rest of a large file.
function* lines(file) {
  const fd = openSync(file, "r")
  try {
    const decoder = new StringDecoder("utf8")
    const chunk = Buffer.alloc(256 * 1024)
    let rest = ""
    for (let size; (size = readSync(fd, chunk)) > 0; ) {
      const parts = (rest + decoder.write(chunk.subarray(0, size))).split("\n")
      rest = parts.pop()
      yield* parts
    }
    yield rest
  } finally {
    closeSync(fd)
  }
}

function* entries(file) {
  for (const line of lines(file)) {
    if (!line.includes('"assistant"') && !line.includes('"user"')) continue
    let entry
    try {
      entry = JSON.parse(line)
    } catch {
      continue // a line that is still being written
    }
    if (entry.isSidechain !== true) yield entry
  }
}

function texts(entry) {
  const content = entry.message?.content
  if (typeof content === "string") return content.trim() ? [content] : []
  return (Array.isArray(content) ? content : []).filter((block) => block.type === "text" && block.text?.trim()).map((block) => block.text)
}

// Without wrappers such as <system-reminder>...</system-reminder>, on one line.
function firstPrompt(file) {
  for (const entry of entries(file)) {
    if (entry.type !== "user" || entry.isMeta) continue
    const text = texts(entry).join(" ").replace(/<([\w-]+)>[^]*?<\/\1>/g, " ").replace(/\s+/g, " ").trim()
    if (text) return text
  }
  return "(no prompt)"
}

function lastReply(file) {
  const all = [...entries(file)].filter((entry) => entry.type === "assistant")
  const at = all.findLastIndex((entry) => texts(entry).length)
  if (at < 0) throw new Stop("no reply in this session yet")
  const last = all[at]
  const id = last.message.id
  const same = all.slice(0, at + 1).filter((entry) => entry === last || (id && entry.message?.id === id))
  return { file, uuid: last.uuid, cwd: last.cwd, texts: same.flatMap(texts) }
}

// --- code spans ---

// Fenced blocks and inline spans, in reading order, unique by text: [{ text, bang }].
function codeSpans(blocks) {
  const spans = new Map()
  const add = (raw) => {
    const trimmed = raw.trim()
    const bang = trimmed.startsWith("!")
    const text = bang ? trimmed.slice(1).trim() : trimmed
    if (!text) return // "with a `!` prefix" in prose
    spans.set(text, { text, bang: bang || (spans.get(text)?.bang ?? false) })
  }
  for (const block of blocks) {
    let fence
    for (const line of block.split(/\r?\n/)) {
      if (fence) {
        if (new RegExp(`^\\s*\`{${fence.ticks},}\\s*$`).test(line)) {
          // Several "! " lines are several commands. In one command, the shell reads "!" as "invert the exit code".
          const code = fence.lines.join("\n").trim()
          for (const command of code.startsWith("!") ? code.split(/\n(?=[ \t]*! )/) : [code]) add(command)
          fence = undefined
        } else {
          fence.lines.push(line.replace(new RegExp(`^\\s{0,${fence.indent}}`), ""))
        }
        continue
      }
      const open = line.match(/^(\s*(?:(?:[-*+]|\d+[.)])\s+)?)(`{3,})[^`]*$/)
      if (open) {
        fence = { indent: open[1].length, ticks: open[2].length, lines: [] }
        continue
      }
      // In a table row the user sees "\|" as "|".
      const inTable = line.trimStart().startsWith("|")
      for (const [, , code] of line.matchAll(/(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)/g)) add(inTable ? code.replaceAll("\\|", "|") : code)
    }
    // A fence that never closes is dropped: the reply was cut off, so the command may be too.
  }
  return [...spans.values()]
}

// --- picking ---

// On Windows every existing file passes: there is no execute bit.
function isExecutable(file) {
  if (!isFile(file)) return false
  try {
    accessSync(file, constants.X_OK)
    return true
  } catch {
    return false
  }
}

function onPath(name) {
  const extensions = WINDOWS ? ["", ...(process.env.PATHEXT ?? ".COM;.EXE;.BAT;.CMD").split(";")] : [""]
  return (process.env.PATH ?? "").split(path.delimiter).filter(Boolean).some((dir) => extensions.some((extension) => isExecutable(path.join(dir, name + extension))))
}

function runnable(command, cwd) {
  let rest = command
  let dir = cwd ?? process.cwd()
  const cd = rest.match(CD_PREFIX)
  if (cd) {
    dir = path.resolve(dir, expandHome(cd[1]))
    rest = rest.slice(cd[0].length)
  }
  for (let env; (env = rest.match(ENV_PREFIX)); ) rest = rest.slice(env[0].length)
  const word = rest.match(/^[^\s;&|]+/)?.[0]
  if (!word) return false
  // These tools: replies say "type `! next 2`", which is not a command to hand over.
  if (/^(?:.*\/\.local\/bin\/)?(?:push|next)$/.test(word)) return false
  // The execute bit keeps out paths of documents, which replies mention a lot.
  if (/[\\/]/.test(word)) return isExecutable(path.resolve(dir, expandHome(word)))
  // One word alone is a name in prose far more often than a command.
  return /\s/.test(command) && (BUILTINS.has(word) || onPath(word))
}

function choose(mode, candidates, number) {
  if (!candidates.length) throw new Stop(mode === "push" ? "no push in the last reply" : "no command in the last reply")
  if (number !== undefined) {
    const pick = candidates[number - 1]
    if (!pick) throw new Stop(`no item ${number}: the last reply has ${candidates.length}`)
    return pick.text
  }
  if (candidates.length === 1) return candidates[0].text
  const list = candidates.map(({ text, bang }, i) => {
    const [first, ...more] = text.split("\n")
    return `  ${i + 1}. ${bang ? "! " : ""}${first}${more.length ? `  (+${more.length} more lines)` : ""}`
  })
  throw new Stop(`${candidates.length} commands in the last reply. Pick one with: ${mode} N\n${list.join("\n")}`)
}

// A push without a cd runs in the worktree that has the branch, so a pre-push hook checks the right code.
function addWorktree(command, cwd) {
  const [, dir, branch] = command.match(PUSH)
  if (dir) return command
  if (!cwd || !isDir(cwd)) throw new Stop(`the folder of the reply is missing (${cwd ?? "none recorded"}). Cannot find the worktree of ${branch}.`)
  const worktree = (git(cwd, "worktree", "list", "--porcelain") ?? "")
    .split(/\r?\n\r?\n/).map((record) => record.split(/\r?\n/))
    .find((lines) => lines.includes(`branch refs/heads/${branch}`))?.[0].replace(/^worktree /, "")
  if (!worktree) throw new Stop(`branch ${branch} is not checked out in any worktree of ${cwd}. A pre-push hook would check the wrong code.`)
  return `cd ${posix(worktree)} && ${command}`
}

// --- running ---

// Not the bash on the Windows PATH, which is often WSL. Same rule as opencode/plugins/ccsetup-guardrails.js.
function bash() {
  if (!WINDOWS) return "bash"
  if (process.env.CCSETUP_BASH) return process.env.CCSETUP_BASH
  const execPath = execFileSync("git", ["--exec-path"], { encoding: "utf8" }).trim()
  return path.resolve(execPath, "..", "..", "..", "bin", "bash.exe")
}

// The reason the guardrails refuse the command, or undefined. Any failure refuses.
function refusal(command, cwd) {
  const input = JSON.stringify({ tool_name: "Bash", tool_input: { command }, cwd })
  for (const script of GUARD_SCRIPTS) {
    const file = GUARD_DIRS.map((dir) => path.join(dir, script)).find(isFile)
    if (!file) return `BLOCKED: guardrail script is missing: ${script} (looked in ${GUARD_DIRS.join(", ")})`
    const env = { ...process.env, PATH: GUARD_PATH }
    const result = spawnSync(bash(), [file], { input, cwd, env, encoding: "utf8", timeout: GUARD_TIMEOUT_MS, killSignal: "SIGKILL" })
    if (result.status !== 0) return result.stderr?.trim() || `BLOCKED: ${script} failed (${result.error?.message ?? `exit code ${result.status}`}).`
  }
  return undefined
}

function parseArgs(argv) {
  const [mode, ...rest] = argv
  const usage = `usage: ${mode === "next" ? "next" : "push"} [N] [-n|--dry-run]`
  if (mode !== "push" && mode !== "next") throw new Stop("usage: handoff.mjs push|next [N] [-n|--dry-run]", 2)
  const options = { mode, number: undefined, dryRun: false }
  for (const arg of rest) {
    if (arg === "-n" || arg === "--dry-run") options.dryRun = true
    else if (/^[1-9]\d*$/.test(arg) && options.number === undefined) options.number = Number(arg)
    else throw new Stop(usage, 2)
  }
  return options
}

function main() {
  const { mode, number, dryRun } = parseArgs(process.argv.slice(2))
  const reply = lastReply(findTranscript())
  const spans = codeSpans(reply.texts)
  let command
  if (mode === "push") {
    command = addWorktree(choose(mode, spans.filter(({ text }) => PUSH.test(text)), number), reply.cwd)
  } else {
    // A "!" only moves a command to the top of the list: which of several to run is the user's choice.
    const candidates = spans.filter(({ text }) => !PUSHISH.test(text) && runnable(text, reply.cwd)).sort((a, b) => b.bang - a.bang)
    command = choose(mode, candidates, number)
    if (!reply.cwd || !isDir(reply.cwd)) throw new Stop(`the folder of the reply is missing (${reply.cwd ?? "none recorded"})`)
  }
  // A push always starts with its own cd, so the folder it starts from does not matter.
  const cwd = reply.cwd && isDir(reply.cwd) ? reply.cwd : process.cwd()

  const key = createHash("sha256").update([reply.file, reply.uuid, command].join("\n")).digest("hex")
  const ran = existsSync(DONE) && readFileSync(DONE, "utf8").split("\n").includes(key)
  if (ran && !dryRun) throw new Stop(`already ran for this reply: ${command}`)
  const refused = refusal(command, cwd)
  if (dryRun) {
    say(`would run: ${command}\nin: ${cwd}\nalready ran for this reply: ${ran ? "yes" : "no"}\nguardrails: ${refused ?? "ok"}`)
    return refused || ran ? 1 : 0
  }
  if (refused) throw new Stop(`${refused}\nnot run: ${command}`)

  say(`+ ${command}`)
  const shell = WINDOWS ? bash() : process.env.SHELL || "bash"
  const result = spawnSync(shell, ["-c", command], { cwd, stdio: "inherit" })
  if (result.error) throw new Stop(`cannot start ${shell}: ${result.error.message}`)
  if (result.status === null) return 128 + (os.constants.signals[result.signal] ?? 0)
  if (result.status === 0) {
    mkdirSync(path.dirname(DONE), { recursive: true })
    appendFileSync(DONE, `${key}\n`)
  }
  return result.status
}

try {
  process.exitCode = main()
} catch (error) {
  if (!(error instanceof Stop)) throw error
  console.error(error.message)
  process.exitCode = error.code
}
