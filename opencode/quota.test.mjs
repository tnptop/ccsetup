// Run with: node opencode/quota.test.mjs
// No real network, keychain, auth file or agy: fetch, execFile and readFile are all injected.
// Groups 1-4 here; the poller, formatting and privacy groups are in quota-display.test.mjs.
import assert from "node:assert/strict"
import path from "node:path"
import {
  claudeConfigDir,
  AGY_TIMEOUT_MS,
  fetchClaude,
  fetchGemini,
  keychainService,
  mapClaude,
  mapGemini,
  readClaudeToken,
} from "./plugins/ccsetup-anchor/quota.js"
import {
  HOUR,
  NOW,
  claudeBody,
  agyLocal,
  agyRunner,
  claudeOpts,
  fetcher,
  files,
  geminiBody,
  geminiOpts,
  iso,
  keychainJson,
  noFiles,
  now,
  runner,
} from "./quota-test-helpers.mjs"

// 1. Config dir and keychain service name
assert.equal(keychainService("/Users/thanapbh/.claude-personal", true), "Claude Code-credentials-545e1623")
assert.equal(keychainService("/h/.claude", false), "Claude Code-credentials")
assert.equal(keychainService(undefined), "Claude Code-credentials")
// Claude Code hashes whenever CLAUDE_CONFIG_DIR is set, even to the default dir.
assert.match(keychainService("/h/.claude", true), /^Claude Code-credentials-[0-9a-f]{8}$/)

const serviceJson = path.join("/h", ".config", "opencode", "service.json")
assert.deepEqual(await claudeConfigDir({ env: { CLAUDE_CONFIG_DIR: "/x" }, home: "/h", readFile: noFiles }), {
  dir: "/x",
  explicit: true,
})
assert.deepEqual(await claudeConfigDir({ env: { CLAUDE_CONFIG_DIR: "~/.c" }, home: "/h", readFile: noFiles }), {
  dir: path.join("/h", ".c"),
  explicit: true,
})
const svc = files({ [serviceJson]: JSON.stringify({ password: "not-read", env: { CLAUDE_CONFIG_DIR: "/h/.claude-personal" } }) })
assert.deepEqual(await claudeConfigDir({ env: {}, home: "/h", readFile: svc }), { dir: "/h/.claude-personal", explicit: true })
// Process env wins over service.json.
assert.equal((await claudeConfigDir({ env: { CLAUDE_CONFIG_DIR: "/x" }, home: "/h", readFile: svc })).dir, "/x")
assert.deepEqual(await claudeConfigDir({ env: {}, home: "/h", readFile: noFiles }), {
  dir: path.join("/h", ".claude"),
  explicit: false,
})
assert.deepEqual(await claudeConfigDir({ env: {}, home: "/h", readFile: files({ [serviceJson]: "{bad" }) }), {
  dir: path.join("/h", ".claude"),
  explicit: false,
})

// macOS reads the hashed keychain entry with execFile (no shell).
const keyCalls = []
assert.deepEqual(
  await readClaudeToken({ platform: "darwin", env: {}, home: "/h", readFile: svc, run: runner(keychainJson, keyCalls), now }),
  { status: "ok", token: "FAKE-CLAUDE-TOKEN" },
)
assert.equal(keyCalls[0].cmd, "security")
assert.deepEqual(keyCalls[0].args, ["find-generic-password", "-s", keychainService("/h/.claude-personal", true), "-w"])
assert.equal(keyCalls[0].opts.shell, undefined)
// Other systems read <configDir>/.credentials.json.
const credFile = files({ [path.join("/c", ".credentials.json")]: keychainJson })
assert.equal(
  (await readClaudeToken({ platform: "linux", env: { CLAUDE_CONFIG_DIR: "/c" }, home: "/h", readFile: credFile, now })).token,
  "FAKE-CLAUDE-TOKEN",
)
assert.deepEqual(await readClaudeToken({ platform: "darwin", env: {}, home: "/h", readFile: noFiles, run: runner(null), now }), {
  status: "no-auth",
})
assert.deepEqual(await readClaudeToken({ platform: "darwin", env: {}, home: "/h", readFile: noFiles, run: runner("not json"), now }), {
  status: "no-auth",
})

console.log("group 1 (config dir, keychain, tokens) passed")

// 2. Claude mapping from the cleaned fixture.
const claudeWindows = mapClaude(claudeBody)
assert.equal(claudeWindows.length, 3)
assert.deepEqual(
  claudeWindows.map((w) => [w.label, w.usedPct, w.scoped, w.idle]),
  [
    ["5h", 32, false, false],
    ["7d", 18, false, false],
    ["Fable", 0, true, false],
  ],
)
assert.equal(claudeWindows[0].resetsAt.getTime(), new Date(iso(NOW + 5.67 * HOUR)).getTime())
// Fallback to five_hour / seven_day when limits[] is missing.
const legacy = mapClaude({ five_hour: { utilization: 40, resets_at: iso(NOW + HOUR) }, seven_day: { utilization: 5, resets_at: null } })
assert.deepEqual(
  legacy.map((w) => [w.label, w.usedPct, w.resetsAt === null]),
  [
    ["5h", 40, false],
    ["7d", 5, true],
  ],
)
assert.equal(mapClaude({ five_hour: { utilization: 0, resets_at: null } })[0].idle, true)
assert.equal(mapClaude({}), null)
assert.equal(mapClaude(undefined), null)
// Unknown kinds are skipped; a scoped limit without a display name uses its model id.
assert.deepEqual(
  mapClaude({ limits: [{ kind: "other", percent: 1 }, { kind: "weekly_scoped", percent: 3, scope: { model: { id: "m1" } } }] }).map(
    (w) => w.label,
  ),
  ["m1"],
)

// 3. Gemini mapping from the cleaned fixture: only the "Gemini Models" group, 5h then 7d.
const geminiWindows = mapGemini(geminiBody(), NOW)
assert.deepEqual(
  geminiWindows.map((w) => [w.label, w.usedPct, w.idle, w.scoped]),
  [
    ["5h", 12, false, false],
    ["7d", 3, false, false],
  ],
)
assert.equal(geminiWindows[0].resetsAt.getTime(), NOW + HOUR)
// reset_time can be missing: no reset shown. Used but missing is not idle.
const noReset = mapGemini(geminiBody({ reset_time: undefined }), NOW)
assert.deepEqual([noReset[0].resetsAt, noReset[0].idle], [null, false])
// Idle: nothing used and the window has not started (no reset, past/zero reset, or a full window away).
assert.equal(mapGemini(geminiBody({ remaining_fraction: 1, reset_time: undefined }), NOW)[0].idle, true)
assert.equal(mapGemini(geminiBody({ remaining_fraction: 1, reset_time: iso(NOW - 60000) }), NOW)[0].idle, true)
assert.equal(mapGemini(geminiBody({ remaining_fraction: 1, reset_time: "0001-01-01T00:00:00Z" }), NOW)[0].idle, true)
assert.equal(mapGemini(geminiBody({ remaining_fraction: 1, reset_time: iso(NOW + 5 * HOUR) }), NOW)[0].idle, true)
assert.equal(mapGemini(geminiBody({}, { remaining_fraction: 1, reset_time: iso(NOW + 168 * HOUR - 30000) }), NOW)[1].idle, true)
// Non-string reset_time is ignored rather than parsed as 1970.
assert.equal(mapGemini(geminiBody({ remaining_fraction: 0.5, reset_time: 0 }), NOW)[0].resetsAt, null)
assert.equal(mapGemini(geminiBody({ remaining_fraction: 0.5, reset_time: false }), NOW)[0].resetsAt, null)
// Nothing used but the window started an hour ago: not idle, 0%.
const started = mapGemini(geminiBody({ remaining_fraction: 1, reset_time: iso(NOW + 4 * HOUR) }), NOW)[0]
assert.deepEqual([started.idle, started.usedPct], [false, 0])
// Used up, and a tiny remainder that still rounds to 100%.
assert.equal(mapGemini(geminiBody({ remaining_fraction: 0 }), NOW)[0].usedPct, 100)
assert.equal(mapGemini(geminiBody({ remaining_fraction: 0.004 }), NOW)[0].usedPct, 100)
// A broken bucket or group does not hide a later valid one.
const dupBucket = mapGemini(
  {
    command: {
      data: {
        groups: [
          {
            name: "Gemini Models",
            buckets: [
              { window: "5h", remaining_fraction: null },
              { window: "5h", remaining_fraction: 0.8, reset_time: iso(NOW + HOUR) },
            ],
          },
        ],
      },
    },
  },
  NOW,
)
assert.deepEqual(dupBucket, [{ label: "5h", usedPct: 20, resetsAt: new Date(NOW + HOUR), idle: false, scoped: false }])
const dupGroup = mapGemini(
  {
    command: {
      data: {
        groups: [{ name: "Gemini Models" }, geminiBody().command.data.groups[0]],
      },
    },
  },
  NOW,
)
assert.deepEqual(
  dupGroup.map((w) => [w.label, w.usedPct]),
  [
    ["5h", 12],
    ["7d", 3],
  ],
)
// A bucket with no number is skipped; no usable bucket, or no Gemini group, is null.
assert.deepEqual(mapGemini(geminiBody({ remaining_fraction: "x" }), NOW).map((w) => w.label), ["7d"])
assert.equal(mapGemini(geminiBody({ remaining_fraction: null }, { remaining_fraction: null }), NOW), null)
const otherOnly = geminiBody()
otherOnly.command.data.groups.shift()
assert.equal(mapGemini(otherOnly, NOW), null)
assert.equal(mapGemini({}), null)
assert.equal(mapGemini(undefined), null)

console.log("groups 2-3 (mapping) passed")

// 4. Status records from the adapters, all with injected readers and fetch.
const claudeCalls = []
const claudeOk = await fetchClaude(claudeOpts({ fetch: fetcher(200, claudeBody, claudeCalls) }))
assert.equal(claudeOk.provider, "claude")
assert.equal(claudeOk.status, "ok")
assert.equal(claudeOk.windows.length, 3)
assert.equal(claudeOk.fetchedAt.getTime(), NOW)
assert.equal(claudeCalls[0].url, "https://api.anthropic.com/api/oauth/usage")
assert.equal(claudeCalls[0].init.method, "GET")
assert.equal(claudeCalls[0].init.headers.Authorization, "Bearer FAKE-CLAUDE-TOKEN")
assert.equal(claudeCalls[0].init.headers["anthropic-beta"], "oauth-2025-04-20")
assert.ok(claudeCalls[0].init.signal instanceof AbortSignal)

// Gemini: execFile "agy usage --json" with no shell and a 15 s timeout; no fetch at all.
const agyCalls = []
const noFetch = async () => assert.fail("gemini must not fetch")
const geminiRec = await fetchGemini(geminiOpts({ run: agyRunner({ agy: JSON.stringify(geminiBody()) }, agyCalls), fetch: noFetch }))
assert.equal(geminiRec.provider, "gemini")
assert.equal(geminiRec.status, "ok")
assert.deepEqual(geminiRec.windows.map((w) => w.label), ["5h", "7d"])
assert.equal(geminiRec.fetchedAt.getTime(), NOW)
assert.deepEqual(agyCalls, [{ cmd: "agy", args: ["usage", "--json"], opts: { timeout: AGY_TIMEOUT_MS } }])
assert.equal(AGY_TIMEOUT_MS, 15000)
// agy not on PATH: ~/.local/bin/agy is tried next. Neither: no-auth (the row hides).
const localCalls = []
const localRec = await fetchGemini(geminiOpts({ run: agyRunner({ [agyLocal]: JSON.stringify(geminiBody()) }, localCalls) }))
assert.equal(localRec.status, "ok")
assert.deepEqual(localCalls.map((c) => c.cmd), ["agy", agyLocal])
assert.equal((await fetchGemini(geminiOpts({ run: agyRunner({}) }))).status, "no-auth")
// Timeout and a non-zero exit back off; neither keeps stderr.
const gTimeout = await fetchGemini(geminiOpts({ run: agyRunner({ agy: { killed: true, signal: "SIGTERM" } }) }))
assert.deepEqual([gTimeout.status, gTimeout.error, gTimeout.backoff], ["error", "timeout", true])
// A SIGTERM without `killed` (runtime differences) is still a timeout.
const gTerm = await fetchGemini(geminiOpts({ run: agyRunner({ agy: { killed: false, signal: "SIGTERM" } }) }))
assert.deepEqual([gTerm.status, gTerm.error, gTerm.backoff], ["error", "timeout", true])
// A crash or outside kill names the signal instead of claiming a timeout.
const gKill = await fetchGemini(geminiOpts({ run: agyRunner({ agy: { killed: false, signal: "SIGKILL" } }) }))
assert.deepEqual([gKill.status, gKill.error, gKill.backoff], ["error", "SIGKILL", true])
// Output too large is a failure, not a timeout (Node sets killed: true here).
const gBuf = await fetchGemini(geminiOpts({ run: agyRunner({ agy: { killed: true, code: "ERR_CHILD_PROCESS_STDIO_MAXBUFFER" } }) }))
assert.deepEqual([gBuf.status, gBuf.error, gBuf.backoff], ["error", "failed", true])
const gExit = await fetchGemini(geminiOpts({ run: agyRunner({ agy: { code: 1 } }) }))
assert.deepEqual([gExit.status, gExit.error, gExit.backoff], ["error", "exit 1", true])
// A status other than SUCCESS (for example signed out) backs off; output that is not JSON does not.
const gStatus = await fetchGemini(geminiOpts({ run: agyRunner({ agy: JSON.stringify({ status: "ERROR", error: "FAKE detail" }) }) }))
assert.deepEqual([gStatus.status, gStatus.error, gStatus.backoff], ["error", "agy error", true])
const gText = await fetchGemini(geminiOpts({ run: agyRunner({ agy: "not json" }) }))
assert.deepEqual([gText.error, gText.backoff], ["bad response", false])
assert.equal((await fetchGemini(geminiOpts({ run: agyRunner({ agy: JSON.stringify({ status: "SUCCESS" }) }) }))).error, "bad response")
// A run function that throws still gives a record.
assert.equal((await fetchGemini(geminiOpts({ run: () => { throw new Error("spawn") } }))).error, "failed")

// Expired token: no request is made.
const noCall = async () => assert.fail("must not fetch")
const expiredKey = JSON.stringify({ claudeAiOauth: { accessToken: "FAKE-CLAUDE-TOKEN", expiresAt: NOW - 1 } })
assert.equal((await fetchClaude(claudeOpts({ run: runner(expiredKey), fetch: noCall }))).status, "expired")
assert.equal((await fetchClaude(claudeOpts({ run: runner(null), fetch: noCall }))).status, "no-auth")
// HTTP 401: error, no backoff. HTTP 429: error with backoff.
const r401 = await fetchClaude(claudeOpts({ fetch: fetcher(401, { error: "secret body" }) }))
assert.deepEqual([r401.status, r401.error, r401.backoff], ["error", "HTTP 401", false])
const r429 = await fetchClaude(claudeOpts({ fetch: fetcher(429, {}) }))
assert.deepEqual([r429.status, r429.error, r429.backoff], ["error", "HTTP 429", true])
// Timeout and network errors back off too.
const timeoutFetch = async () => {
  throw Object.assign(new Error("The operation was aborted due to timeout"), { name: "TimeoutError" })
}
const rTimeout = await fetchClaude(claudeOpts({ fetch: timeoutFetch }))
assert.deepEqual([rTimeout.status, rTimeout.error, rTimeout.backoff], ["error", "timeout", true])
const rNet = await fetchClaude(claudeOpts({ fetch: async () => { throw new TypeError("fetch failed") } }))
assert.deepEqual([rNet.error, rNet.backoff], ["network", true])
// A body that is not JSON, or has no usage fields.
const badJson = async () => ({ ok: true, status: 200, json: async () => { throw new SyntaxError("x") } })
assert.equal((await fetchClaude(claudeOpts({ fetch: badJson }))).error, "bad response")
assert.equal((await fetchClaude(claudeOpts({ fetch: fetcher(200, { nothing: 1 }) }))).error, "bad response")
// The record keeps no body field.
assert.deepEqual(Object.keys(claudeOk).sort(), ["fetchedAt", "provider", "status", "windows"])
assert.deepEqual(Object.keys(geminiRec).sort(), ["fetchedAt", "provider", "status", "windows"])

console.log("group 4 (status) passed")

await import("./quota-display.test.mjs")
