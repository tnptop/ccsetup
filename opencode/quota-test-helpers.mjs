// Shared fakes and cleaned fixtures for quota.test.mjs and quota-display.test.mjs.
// No real network, keychain, auth file or agy: fetch, execFile and readFile are all injected.
import path from "node:path"

// Fixed local clock: Friday 2026-11-20 12:00 local time.
export const NOW = new Date(2026, 10, 20, 12, 0).getTime()
export const now = () => NOW
export const HOUR = 3600 * 1000
export const iso = (ms) => new Date(ms).toISOString()

// Fake file system: path -> text. Missing paths reject like ENOENT.
export const files = (map) => async (file) => {
  if (file in map) return map[file]
  throw Object.assign(new Error(`ENOENT ${file}`), { code: "ENOENT" })
}
export const noFiles = files({})

// Fake execFile: records the call and answers with stdout, or an error when stdout is null.
export const runner =
  (stdout, calls = []) =>
  (cmd, args, opts, done) => {
    calls.push({ cmd, args, opts })
    stdout === null ? done(new Error("not found")) : done(null, stdout)
  }

// Fake fetch: records the call and answers with a status and body.
export const fetcher =
  (status, body, calls = []) =>
  async (url, init) => {
    calls.push({ url, init })
    return { ok: status >= 200 && status < 300, status, json: async () => body }
  }

// Keychain JSON with a fake token.
export const keychainJson = JSON.stringify({ claudeAiOauth: { accessToken: "FAKE-CLAUDE-TOKEN", expiresAt: NOW + HOUR } })

// Cleaned fixture of the 2026-11-20 Claude response shape (numbers made up).
export const claudeBody = {
  limits: [
    { kind: "session", group: "g", percent: 32, severity: "ok", resets_at: iso(NOW + 5.67 * HOUR), scope: null, is_active: true },
    { kind: "weekly_all", group: "g", percent: 18, severity: "ok", resets_at: iso(NOW + 72 * HOUR), scope: null, is_active: true },
    {
      kind: "weekly_scoped",
      group: "g",
      percent: 0,
      severity: "ok",
      resets_at: iso(NOW + 72 * HOUR),
      scope: { model: { id: null, display_name: "Fable" }, surface: null },
      is_active: false,
    },
  ],
  five_hour: { utilization: 32, resets_at: iso(NOW + 5.67 * HOUR) },
  seven_day: { utilization: 18, resets_at: iso(NOW + 72 * HOUR) },
}

// Cleaned fixture of the 2026-12-09 `agy usage --json` shape (numbers made up, text shortened).
// The "Claude and GPT models" group must be skipped.
export const geminiBody = (fiveHour = {}, weekly = {}) => ({
  conversation_id: "",
  status: "SUCCESS",
  response: "Gemini Models\tFive Hour Limit Remaining\t88%",
  command: {
    name: "usage",
    data: {
      description: "Account quota usage",
      groups: [
        {
          name: "Gemini Models",
          description: "d",
          buckets: [
            { id: "gemini-weekly", name: "Weekly Limit Remaining", window: "weekly", remaining_fraction: 0.97, reset_time: iso(NOW + 72 * HOUR), ...weekly },
            { id: "gemini-5h", name: "Five Hour Limit Remaining", window: "5h", remaining_fraction: 0.876, reset_time: iso(NOW + HOUR), ...fiveHour },
          ],
        },
        {
          name: "Claude and GPT models",
          description: "d",
          buckets: [
            { id: "3p-weekly", name: "Weekly Limit Remaining", window: "weekly", remaining_fraction: 0.1 },
            { id: "3p-5h", name: "Five Hour Limit Remaining", window: "5h", remaining_fraction: 0.2 },
          ],
        },
      ],
    },
  },
})

// Fake execFile for agy: answers per command path. A string is stdout; an object is the error
// execFile would pass ({ code: "ENOENT" }, { code: 1 }, { killed: true, signal: "SIGTERM" }).
// A command with no answer is missing (ENOENT).
export const agyRunner =
  (answers, calls = []) =>
  (cmd, args, opts, done) => {
    calls.push({ cmd, args, opts })
    const a = answers[cmd] ?? { code: "ENOENT" }
    typeof a === "string" ? done(null, a) : done(Object.assign(new Error("FAKE agy stderr"), a), "")
  }
export const agyLocal = path.join("/h", ".local", "bin", "agy")

export const claudeOpts = (extra = {}) => ({
  platform: "darwin",
  env: { CLAUDE_CONFIG_DIR: "/c" },
  home: "/h",
  readFile: noFiles,
  run: runner(keychainJson),
  now,
  ...extra,
})
export const geminiOpts = (extra = {}) => ({ home: "/h", run: agyRunner({ agy: JSON.stringify(geminiBody()) }), now, ...extra })
