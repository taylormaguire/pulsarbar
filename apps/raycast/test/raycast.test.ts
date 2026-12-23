import assert from "node:assert/strict";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import {
  buildUpcomingICS,
  buildWeeklyMarkdownDigest,
  cleanText,
  formatCountdown,
  formatTokens,
} from "../src/lib/format.ts";
import { decodeHistoryArchive, loadDashboardData, parsePulsarDate } from "../src/lib/history.ts";
import {
  cleanRepoName,
  defaultCachePath,
  scanClaudeCodeDir,
  scanCodexLocalDir,
  scanGeminiCliDir,
  scanOpenCodeDir,
} from "../src/lib/local-agents.ts";
import { isSafeLocalFolderPath } from "../src/lib/path-safety.ts";

test("parsePulsarDate handles Apple reference seconds, Unix seconds, and ISO-8601", () => {
  // 2026-12-12T00:00:00Z = Unix 1797033600 = Apple ref 818726400
  const apple = parsePulsarDate(818_726_400);
  const iso = parsePulsarDate("2026-12-12T00:00:00Z");
  assert.ok(apple && iso);
  assert.equal(apple.toISOString(), "2026-12-12T00:00:00.000Z");
  assert.equal(iso.toISOString(), "2026-12-12T00:00:00.000Z");
  assert.equal(parsePulsarDate("not-a-date"), null);
});

test("decodeHistoryArchive supports macOS & Desktop schemas, splits Gemini vs AGY 3P, inserts offline gaps, and builds headroom/timeline", () => {
  const now = new Date("2026-12-12T18:00:00Z");
  const archive = JSON.stringify({
    version: 1,
    samples: [
      {
        provider: "claude",
        id: "11111111-1111-4111-8111-111111111111",
        snapshot: {
          fetchedAt: "2026-12-10T10:00:00Z",
          plan: "Max",
          windows: [{ title: "Weekly · All models", usedPercent: 20, resetsAt: "2026-12-19T10:00:00Z" }],
        },
      },
      {
        provider: "claude",
        id: "22222222-2222-4222-8222-222222222222",
        accountID: "00000000-0000-4000-8000-000000000001",
        snapshot: {
          fetchedAt: "2026-12-12T17:45:00Z",
          plan: "Max",
          windows: [
            { title: "Weekly · All models", usedPercent: 45, resetsAt: "2026-12-19T10:00:00Z" },
            { title: "5-hour session", usedPercent: 85, resetsAt: "2026-12-12T20:00:00Z" },
          ],
          manualResets: [{ title: "Bonus reset", expiresAt: "2026-12-13T18:00:00Z" }],
        },
      },
      {
        provider: "gemini",
        id: "gemini",
        fetchedAt: "2026-12-12T17:50:00Z",
        windows: [
          { title: "Gemini Models · 5h", used: 12, resetsAt: "2026-12-12T22:00:00Z" },
          { title: "Claude & GPT Partner · Weekly", used: 100, resetsAt: "2026-12-18T12:00:00Z" },
        ],
      },
      {
        provider: "codex",
        id: "codex",
        fetchedAt: "2026-12-12T17:55:00Z",
        windows: [{ title: "Weekly", used: 5, resetsAt: "2026-12-19T12:00:00Z" }],
      },
    ],
    ampReports: [
      { id: "amp", start: "2026-12-08T00:00:00Z", recordedCostUSD: 19.5, includedOrbHours: 4.2 },
    ],
  });

  const data = decodeHistoryArchive(archive, null, now);
  assert.equal(data.accounts.length, 3);

  // Gemini and AGY · Claude/GPT must be separate gauges
  const geminiGauge = data.gauges.find((g) => g.title === "Gemini");
  const partnerGauge = data.gauges.find((g) => g.title === "AGY · Claude/GPT");
  assert.ok(geminiGauge && partnerGauge);
  assert.equal(geminiGauge.usedPercent, 12);
  assert.equal(partnerGauge.usedPercent, 100);

  // Most headroom should pick Codex (95% remaining) over Gemini (88% remaining)
  assert.equal(data.headroom[0]?.provider, "codex");
  assert.equal(data.headroom[0]?.remainingPercent, 95);

  // Claude had >6h offline gap between Dec 10 and Dec 12 -> must insert a null break in trendPoints
  const claudeAcc = data.accounts.find((a) => a.provider === "claude");
  assert.ok(claudeAcc);
  assert.equal(claudeAcc.trendPoints.some((p) => p.value === null), true);

  // Upcoming events should include both quota resets and the urgent 24h bonus voucher expiry
  const voucher = data.upcoming.find((e) => e.kind === "voucher-expiry");
  assert.ok(voucher);
  assert.equal(voucher.urgent, true);

  // ICS & Digest formatting
  const ics = buildUpcomingICS(data.upcoming, now);
  assert.ok(ics.includes("BEGIN:VCALENDAR"));
  assert.ok(ics.includes("BEGIN:VALARM"));
  const digest = buildWeeklyMarkdownDigest(data, null, now);
  assert.ok(digest.includes("Most headroom right now"));
  assert.ok(!digest.includes("00000000-0000-4000-8000-000000000001"));
});

test("loadDashboardData streams multi-record archives and rejects symlinked history files", async () => {
  const tmp = await fs.mkdtemp(path.join(os.tmpdir(), "pulsarbar-raycast-"));
  try {
    const real = path.join(tmp, "real.json");
    const link = path.join(tmp, "link.json");
    const archive = JSON.stringify({
      version: 1,
      samples: [
        {
          provider: "claude",
          id: "sample-1",
          snapshot: {
            fetchedAt: "2026-12-12T17:00:00Z",
            plan: "Ultra",
            windows: [{ title: "Weekly · All models", usedPercent: 42, resetsAt: "2026-12-19T10:00:00Z" }],
          },
        },
        {
          provider: "codex",
          id: "sample-2",
          snapshot: {
            fetchedAt: "2026-12-12T17:05:00Z",
            windows: [{ title: "Weekly", usedPercent: 10, resetsAt: "2026-12-19T12:00:00Z" }],
          },
        },
      ],
      ampReports: [{ id: "amp", start: "2026-12-08T00:00:00Z", recordedCostUSD: 12.5 }],
    });
    await fs.writeFile(real, archive);
    await fs.symlink(real, link);

    const streamed = await loadDashboardData(real, new Date("2026-12-12T18:00:00Z"));
    assert.equal(streamed.accounts.length, 2);
    assert.equal(streamed.headroom[0]?.provider, "codex");

    const data = await loadDashboardData(link);
    assert.equal(data.accounts.length, 0);
    assert.ok(data.error);
  } finally {
    await fs.rm(tmp, { recursive: true, force: true });
  }
});

test("streamClaudeFile handles >300 KB oversized JSONL lines in O(1) RAM", async () => {
  const tmp = await fs.mkdtemp(path.join(os.tmpdir(), "pulsarbar-bigline-"));
  const now = new Date("2026-12-12T18:00:00Z");
  try {
    const dir = path.join(tmp, "proj");
    await fs.mkdir(dir, { recursive: true });
    const hugePadding = "A".repeat(320_000);
    const bigLine = JSON.stringify({
      sessionId: "big-sess",
      timestamp: "2026-12-12T17:30:00Z",
      cwd: "/Users/dev/work/bigrepo",
      message: {
        id: "msg_big_1",
        model: "claude-opus-4-6",
        content: hugePadding,
        usage: { input_tokens: 500, output_tokens: 1500, cache_read_input_tokens: 8000, cache_creation_input_tokens: 0 },
      },
    });
    await fs.writeFile(path.join(dir, "huge.jsonl"), bigLine + "\n");
    const res = await scanClaudeCodeDir(tmp, now);
    assert.equal(res.last24h.sessions, 1);
    assert.equal(res.last24h.outputTokens, 1500);
    assert.equal(res.last24h.cacheReadTokens, 8000);
    assert.equal(res.last24h.repos[0]?.name, "bigrepo");
  } finally {
    await fs.rm(tmp, { recursive: true, force: true });
  }
});

test("local-agents scanners deduplicate Claude streaming chunks, read Codex head+tail, skip symlinks, and attribute repos", async () => {
  const tmp = await fs.mkdtemp(path.join(os.tmpdir(), "pulsarbar-agents-"));
  const now = new Date("2026-12-12T18:00:00Z");
  try {
    const claudeDir = path.join(tmp, "claude", "proj");
    await fs.mkdir(claudeDir, { recursive: true });
    const claudeFile = path.join(claudeDir, "s1.jsonl");
    await fs.writeFile(
      claudeFile,
      [
        JSON.stringify({
          sessionId: "sess-1",
          timestamp: "2026-12-12T17:00:00Z",
          cwd: "/Users/dev/work/pulsarbar",
          message: {
            id: "msg-1",
            model: "claude-opus-4-6",
            usage: { input_tokens: 100, output_tokens: 50, cache_read_input_tokens: 900, cache_creation_input_tokens: 0 },
          },
        }),
        JSON.stringify({
          sessionId: "sess-1",
          timestamp: "2026-12-12T17:00:05Z",
          cwd: "/Users/dev/work/pulsarbar",
          message: {
            id: "msg-1",
            model: "claude-opus-4-6",
            usage: { input_tokens: 100, output_tokens: 200, cache_read_input_tokens: 900, cache_creation_input_tokens: 0 },
          },
        }),
      ].join("\n"),
    );
    await fs.symlink(claudeFile, path.join(claudeDir, "evil-link.jsonl"));

    const claudeRes = await scanClaudeCodeDir(path.join(tmp, "claude"), now);
    assert.equal(claudeRes.last24h.sessions, 1);
    assert.equal(claudeRes.last24h.messages, 1); // deduplicated msg-1 + skipped symlink
    assert.equal(claudeRes.last24h.outputTokens, 200);
    assert.equal(claudeRes.last24h.repos[0]?.name, "pulsarbar");

    const codexDir = path.join(tmp, "codex", "2026", "12", "12");
    await fs.mkdir(codexDir, { recursive: true });
    const codexFile = path.join(codexDir, "rollout.jsonl");
    await fs.writeFile(
      codexFile,
      [
        JSON.stringify({
          type: "session_meta",
          payload: { id: "cx-1", cwd: "/Users/dev/work/pulsarbar", timestamp: "2026-12-12T16:00:00Z" },
        }),
        JSON.stringify({ type: "turn_context", payload: { model: "gpt-5-codex" } }),
        JSON.stringify({
          type: "event_msg",
          timestamp: "2026-12-12T16:30:00Z",
          payload: {
            type: "token_count",
            info: {
              total_token_usage: {
                input_tokens: 100_000,
                cached_input_tokens: 80_000,
                output_tokens: 5_000,
                reasoning_output_tokens: 1_000,
              },
            },
          },
        }),
      ].join("\n"),
    );

    const codexRes = await scanCodexLocalDir(path.join(tmp, "codex"), now);
    assert.equal(codexRes.last24h.sessions, 1);
    assert.equal(codexRes.last24h.inputTokens, 20_000); // uncached = 100k - 80k
    assert.equal(codexRes.last24h.cacheReadTokens, 80_000);
    // OpenAI's output_tokens already includes reasoning_output_tokens (must not double-count!).
    assert.equal(codexRes.last24h.outputTokens, 5_000);
    assert.equal(codexRes.last24h.repos[0]?.name, "pulsarbar");
  } finally {
    await fs.rm(tmp, { recursive: true, force: true });
  }
});

test("security hardening: bundle/UNC rejection, private cache dir, UTF-8 chunk boundary, ICS/Digest safety", async () => {
  // Path safety rejects bundles, UNC shares, relative paths, and control characters.
  assert.equal(isSafeLocalFolderPath("/Users/dev/work/pulsarbar"), true);
  assert.equal(isSafeLocalFolderPath("/Applications/Calculator.app"), false);
  assert.equal(isSafeLocalFolderPath("/Users/dev/evil.app/Contents"), false);
  assert.equal(isSafeLocalFolderPath("/Users/dev/run.command"), false);
  assert.equal(isSafeLocalFolderPath("/Users/dev/installer.pkg"), false);
  assert.equal(isSafeLocalFolderPath("\\\\evil-server\\share"), false);
  assert.equal(isSafeLocalFolderPath("//evil-server/share"), false);
  assert.equal(isSafeLocalFolderPath("relative/folder"), false);
  assert.equal(isSafeLocalFolderPath("/tmp/bad\npath"), false);

  // Cache file must NOT live in shared world-writable os.tmpdir().
  const cachePath = defaultCachePath();
  assert.equal(cachePath.startsWith(os.tmpdir()), false, `cachePath should be private: ${cachePath}`);

  // UTF-8 multi-byte characters straddling a 64 KB chunk boundary must decode cleanly.
  const tmp = await fs.mkdtemp(path.join(os.tmpdir(), "pulsarbar-utf8-"));
  try {
    const pad = "x".repeat(65_530);
    const archivePath = path.join(tmp, "history.json");
    const archive = JSON.stringify({
      version: 1,
      samples: [
        {
          provider: "claude",
          id: "claude",
          snapshot: {
            fetchedAt: "2026-12-12T17:00:00Z",
            plan: pad,
            windows: [{ title: "All models · Weekly", usedPercent: 33, resetsAt: "2026-12-19T10:00:00Z" }],
          },
        },
      ],
    });
    await fs.writeFile(archivePath, archive, "utf8");
    const loaded = await loadDashboardData(archivePath, new Date("2026-12-12T18:00:00Z"));
    assert.equal(loaded.accounts.length, 1);
    assert.equal(loaded.accounts[0]?.limits[0]?.name, "All models · Weekly");
  } finally {
    await fs.rm(tmp, { recursive: true, force: true });
  }

  // ICS strips CR/LF and sanitizes UID; Digest omits private repo names.
  const now = new Date("2026-12-12T12:00:00Z");
  const ics = buildUpcomingICS(
    [
      {
        id: "bad\r\nUID:injected",
        kind: "quota-reset",
        provider: "claude",
        title: "Claude\r\nSUMMARY:Spoof",
        detail: "80% used",
        date: new Date("2026-12-12T18:00:00Z"),
        urgent: false,
      },
    ],
    now,
  );
  assert.ok(ics.includes("UID:badUIDinjected@pulsarbar.local"), ics);
  assert.equal(ics.includes("\r\nSUMMARY:Spoof"), false);

  const digest = buildWeeklyMarkdownDigest(
    { accounts: [], gauges: [], headroom: [], upcoming: [], sourcePath: null, updatedAt: now, error: null },
    {
      hasActivity: true,
      claude24h: { sessions: 0, messages: 0, inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheCreationTokens: 0, totalTokens: 0, cacheHitPercent: 0, estimatedUsd: 0, topModel: null, repos: [] },
      claude7d: { sessions: 1, messages: 2, inputTokens: 100, outputTokens: 200, cacheReadTokens: 700, cacheCreationTokens: 0, totalTokens: 1000, cacheHitPercent: 70, estimatedUsd: 0.5, topModel: "Claude Opus", repos: [{ name: "confidential-client-app", sessions: 1, tokens: 1000, estimatedUsd: 0.5 }] },
      codex24h: { sessions: 0, messages: 0, inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheCreationTokens: 0, totalTokens: 0, cacheHitPercent: 0, estimatedUsd: 0, topModel: null, repos: [] },
      codex7d: { sessions: 0, messages: 0, inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheCreationTokens: 0, totalTokens: 0, cacheHitPercent: 0, estimatedUsd: 0, topModel: null, repos: [] },
      combined24h: { sessions: 0, messages: 0, inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheCreationTokens: 0, totalTokens: 0, cacheHitPercent: 0, estimatedUsd: 0, topModel: null, repos: [] },
      combined7d: { sessions: 1, messages: 2, inputTokens: 100, outputTokens: 200, cacheReadTokens: 700, cacheCreationTokens: 0, totalTokens: 1000, cacheHitPercent: 70, estimatedUsd: 0.5, topModel: "Claude Opus", repos: [{ name: "confidential-client-app", sessions: 1, tokens: 1000, estimatedUsd: 0.5 }] },
    },
    now,
  );
  assert.equal(digest.includes("confidential-client-app"), false);
});

test("format helpers sanitize control/bidi chars and format tokens & countdowns", () => {
  assert.equal(cleanText("Hello\u001b[31m\u202EWorld\n"), "Hello[31mWorld");
  assert.equal(cleanRepoName("/Users/dev/work/pulsarbar/"), "pulsarbar");
  assert.equal(formatTokens(2_980_000_000), "2.98B");
  assert.equal(formatTokens(42_500_000), "42.5M");
  const now = new Date("2026-12-12T12:00:00Z");
  assert.equal(formatCountdown(new Date("2026-12-12T14:30:00Z"), now), "2h 30m");
  assert.equal(formatCountdown(new Date("2026-12-15T15:00:00Z"), now), "3d 3h");
});

test("Gemini CLI and OpenCode scanners parse local logs and reject symlinks", async () => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "pulsarbar-raycast-extra-"));
  try {
    const now = new Date();
    const recent = new Date(now.getTime() - 1800 * 1000).toISOString();

    const chats = path.join(dir, "gemini", "pulsarbar", "chats");
    await fs.mkdir(chats, { recursive: true });
    const gemPayload = JSON.stringify({
      sessionId: "g-1",
      startTime: recent,
      cwd: "/Users/dev/pulsarbar",
      messages: [
        { id: "m1", type: "gemini", timestamp: recent, model: "gemini-2.5-pro", tokens: { input: 6000, output: 1500, cached: 2000, thoughts: 500 } },
        { id: "m1", type: "gemini", timestamp: recent, model: "gemini-2.5-pro", tokens: { input: 6000, output: 1500, cached: 2000, thoughts: 500 } },
      ],
    });
    await fs.writeFile(path.join(chats, "session-1.json"), gemPayload);
    if (process.platform !== "win32") {
      const outside = path.join(dir, "outside.json");
      await fs.writeFile(outside, gemPayload);
      await fs.symlink(outside, path.join(chats, "session-link.json"));
    }
    const gemRes = await scanGeminiCliDir(path.join(dir, "gemini"), now);
    assert.equal(gemRes.last24h.sessions, 1);
    assert.equal(gemRes.last24h.messages, 1);
    assert.equal(gemRes.last24h.totalTokens, 8000);
    assert.equal(gemRes.last24h.repos[0]?.name, "pulsarbar");

    const ocDir = path.join(dir, "opencode", "ses_1");
    await fs.mkdir(ocDir, { recursive: true });
    await fs.writeFile(
      path.join(ocDir, "msg_1.json"),
      JSON.stringify({
        role: "assistant",
        sessionID: "ses_1",
        modelID: "claude-sonnet-4-5",
        time: { created: now.getTime() - 900_000 },
        path: { cwd: "/Users/dev/edge-api" },
        tokens: { input: 4000, output: 1000, reasoning: 500, cache: { read: 2500, write: 0 } },
      }),
    );
    const ocRes = await scanOpenCodeDir(path.join(dir, "opencode"), now);
    assert.equal(ocRes.last24h.sessions, 1);
    assert.equal(ocRes.last24h.totalTokens, 8000);
    assert.equal(ocRes.last24h.repos[0]?.name, "edge-api");
  } finally {
    await fs.rm(dir, { recursive: true, force: true });
  }
});
