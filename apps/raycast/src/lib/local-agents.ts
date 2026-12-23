import crypto from "node:crypto";
import { constants as fsConstants } from "node:fs";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { StringDecoder } from "node:string_decoder";
import { cleanText } from "./format";
import type { AgentWindowStats, LocalAgentSummary, RepoStat } from "./types";

const MAX_FILES_PER_ROOT = 500;
const MAX_SCAN_DEPTH = 8;
const STREAM_CHUNK_BYTES = 64 * 1024;
const MAX_BUFFERED_LINE_CHARS = 256 * 1024;
const LARGE_LINE_HEAD_CHARS = 4 * 1024;
const LARGE_LINE_TAIL_CHARS = 16 * 1024;
const CODEX_HEAD_BYTES = 32 * 1024;
const CODEX_TAIL_BYTES = 256 * 1024;
const CODEX_TAIL_FALLBACK_BYTES = 2 * 1024 * 1024;
const DAY_MS = 24 * 3600 * 1000;
const WEEK_MS = 7 * DAY_MS;
const CACHE_VERSION = 2;
const MAX_CACHE_ENTRIES = 600;
const MAX_CACHE_BYTES = 2 * 1024 * 1024;

interface CachedMessageSummary {
  tsMs: number;
  sessionId: string;
  model: string;
  cwd?: string;
  messages: number;
  input: number;
  output: number;
  cacheRead: number;
  cacheCreate: number;
}

interface CachedFileRecord {
  mtimeMs: number;
  size: number;
  items: CachedMessageSummary[];
}

interface DiskCache {
  version: number;
  files: Record<string, CachedFileRecord>;
}

function emptyWindow(): AgentWindowStats {
  return {
    sessions: 0,
    messages: 0,
    inputTokens: 0,
    outputTokens: 0,
    cacheReadTokens: 0,
    cacheCreationTokens: 0,
    totalTokens: 0,
    cacheHitPercent: 0,
    estimatedUsd: 0,
    topModel: null,
    repos: [],
  };
}

export function cleanRepoName(cwd: unknown): string | null {
  if (typeof cwd !== "string") return null;
  const trimmed = cwd.trim().replace(/[\\/]+$/, "");
  if (!trimmed) return null;
  const base = path.basename(trimmed);
  const cleaned = cleanText(base, 48);
  if (!cleaned || cleaned === "." || cleaned === ".." || cleaned === "/") return null;
  return cleaned;
}

function claudeModelPricePerMillion(model: string): {
  input: number;
  output: number;
  cacheRead: number;
  cacheCreate: number;
  display: string;
} {
  const m = model.toLowerCase();
  if (m.includes("haiku")) {
    return { input: 1, output: 5, cacheRead: 0.1, cacheCreate: 1.25, display: "Claude Haiku" };
  }
  if (m.includes("sonnet")) {
    return { input: 3, output: 15, cacheRead: 0.3, cacheCreate: 3.75, display: "Claude Sonnet" };
  }
  if (m.includes("fable")) {
    return { input: 5, output: 25, cacheRead: 0.5, cacheCreate: 6.25, display: "Claude Fable" };
  }
  if (m.includes("opus")) {
    const legacy = m.includes("opus-4-0") || m.includes("opus-4-1") || m.includes("opus-20250514");
    return legacy
      ? { input: 15, output: 75, cacheRead: 1.5, cacheCreate: 18.75, display: "Claude Opus" }
      : { input: 5, output: 25, cacheRead: 0.5, cacheCreate: 6.25, display: "Claude Opus" };
  }
  return { input: 3, output: 15, cacheRead: 0.3, cacheCreate: 3.75, display: "Claude" };
}

function codexModelPricePerMillion(model: string): {
  input: number;
  output: number;
  cacheRead: number;
  display: string;
} {
  // Unified with Rust provider-core & macOS Swift CodexLocalTelemetryScanner rates.
  const m = model.toLowerCase();
  if (m.includes("mini") || m.includes("nano")) {
    return { input: 0.4, output: 1.6, cacheRead: 0.1, display: cleanText(model, 32) || "GPT-5 Mini" };
  }
  if (m.includes("pro")) {
    return { input: 15, output: 60, cacheRead: 1.5, display: cleanText(model, 32) || "GPT-5 Pro" };
  }
  return { input: 2.5, output: 10, cacheRead: 0.25, display: cleanText(model, 32) || "GPT-5 Codex" };
}

export function defaultCachePath(): string {
  const home = os.homedir();
  if (process.platform === "darwin") {
    return path.join(home, "Library", "Caches", "PULSARBAR", "raycast-agent-cache.json");
  }
  if (process.platform === "win32") {
    const localApp = process.env.LOCALAPPDATA || path.join(home, "AppData", "Local");
    return path.join(localApp, "PULSARBAR", "raycast-agent-cache.json");
  }
  const xdgCache = process.env.XDG_CACHE_HOME && path.isAbsolute(process.env.XDG_CACHE_HOME)
    ? process.env.XDG_CACHE_HOME
    : path.join(home, ".cache");
  return path.join(xdgCache, "pulsarbar", "raycast-agent-cache.json");
}

async function readDiskCache(cachePath: string): Promise<DiskCache> {
  let fh: fs.FileHandle | null = null;
  try {
    const flags = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0);
    fh = await fs.open(cachePath, flags);
    const st = await fh.stat();
    if (!st.isFile() || st.size > MAX_CACHE_BYTES) return { version: CACHE_VERSION, files: {} };
    if (process.platform !== "win32" && typeof process.getuid === "function" && st.uid !== process.getuid()) {
      return { version: CACHE_VERSION, files: {} };
    }
    const raw = await fh.readFile("utf8");
    const parsed = JSON.parse(raw) as DiskCache;
    if (parsed?.version !== CACHE_VERSION || !parsed.files || typeof parsed.files !== "object") {
      return { version: CACHE_VERSION, files: {} };
    }
    return parsed;
  } catch {
    return { version: CACHE_VERSION, files: {} };
  } finally {
    await fh?.close().catch(() => undefined);
  }
}

async function writeDiskCache(cachePath: string, cache: DiskCache): Promise<void> {
  const entries = Object.entries(cache.files);
  if (entries.length > MAX_CACHE_ENTRIES) {
    entries.sort((a, b) => b[1].mtimeMs - a[1].mtimeMs);
    cache.files = Object.fromEntries(entries.slice(0, MAX_CACHE_ENTRIES));
  }
  const cacheDir = path.dirname(cachePath);
  const tmpPath = path.join(cacheDir, `.raycast-cache-${crypto.randomUUID()}.tmp`);
  let fh: fs.FileHandle | null = null;
  try {
    await fs.mkdir(cacheDir, { recursive: true, mode: 0o700 });
    const dirStat = await fs.lstat(cacheDir);
    if (!dirStat.isDirectory() || dirStat.isSymbolicLink()) return;
    if (process.platform !== "win32" && typeof process.getuid === "function" && dirStat.uid !== process.getuid()) {
      return;
    }
    const existing = await fs.lstat(cachePath).catch(() => null);
    if (existing && (existing.isSymbolicLink() || !existing.isFile())) return;

    const payload = JSON.stringify(cache);
    if (payload.length > MAX_CACHE_BYTES) return;
    const flags =
      fsConstants.O_WRONLY | fsConstants.O_CREAT | fsConstants.O_EXCL | (fsConstants.O_NOFOLLOW ?? 0);
    fh = await fs.open(tmpPath, flags, 0o600);
    await fh.writeFile(payload, "utf8");
    await fh.close();
    fh = null;
    await fs.rename(tmpPath, cachePath);
  } catch {
    await fh?.close().catch(() => undefined);
    await fs.unlink(tmpPath).catch(() => undefined);
  }
}

async function collectRecentJsonl(
  rootDir: string,
  cutoffMs: number,
  maxFiles: number,
  pruneCodexDates = false,
): Promise<{ file: string; mtimeMs: number; size: number }[]> {
  const results: { file: string; mtimeMs: number; size: number }[] = [];
  const stack: { dir: string; depth: number; y?: number; m?: number }[] = [{ dir: rootDir, depth: 0 }];
  const minDate = new Date(cutoffMs - 2 * DAY_MS);
  const minY = minDate.getUTCFullYear();
  const minYM = minY * 100 + (minDate.getUTCMonth() + 1);
  const minYMD = minYM * 100 + minDate.getUTCDate();

  while (stack.length > 0) {
    const node = stack.pop()!;
    if (node.depth > MAX_SCAN_DEPTH) continue;
    let entries;
    try {
      const st = await fs.lstat(node.dir);
      if (!st.isDirectory() || st.isSymbolicLink()) continue;
      entries = await fs.readdir(node.dir, { withFileTypes: true });
    } catch {
      continue;
    }
    const candidateFiles: string[] = [];
    for (const entry of entries) {
      if (entry.isSymbolicLink()) continue;
      const full = path.join(node.dir, entry.name);
      if (entry.isDirectory()) {
        if (pruneCodexDates) {
          if (node.depth === 0 && /^\d{4}$/.test(entry.name)) {
            const y = Number(entry.name);
            if (y < minY) continue;
            stack.push({ dir: full, depth: 1, y });
            continue;
          }
          if (node.depth === 1 && node.y !== undefined && /^\d{1,2}$/.test(entry.name)) {
            const m = Number(entry.name);
            if (node.y * 100 + m < minYM) continue;
            stack.push({ dir: full, depth: 2, y: node.y, m });
            continue;
          }
          if (node.depth === 2 && node.y !== undefined && node.m !== undefined && /^\d{1,2}$/.test(entry.name)) {
            const d = Number(entry.name);
            if (node.y * 10000 + node.m * 100 + d < minYMD) continue;
            stack.push({ dir: full, depth: 3 });
            continue;
          }
        }
        stack.push({ dir: full, depth: node.depth + 1 });
      } else if (entry.isFile() && entry.name.endsWith(".jsonl")) {
        candidateFiles.push(full);
      }
    }
    // Batch lstat in small groups of 16 for fast I/O without FD exhaustion.
    for (let i = 0; i < candidateFiles.length; i += 16) {
      const batch = candidateFiles.slice(i, i + 16);
      const stats = await Promise.all(
        batch.map(async (full) => {
          try {
            const st = await fs.lstat(full);
            if (!st.isFile() || st.isSymbolicLink() || st.mtimeMs < cutoffMs || st.size === 0) return null;
            return { file: full, mtimeMs: st.mtimeMs, size: st.size };
          } catch {
            return null;
          }
        }),
      );
      for (const item of stats) {
        if (item) results.push(item);
      }
    }
  }

  results.sort((a, b) => b.mtimeMs - a.mtimeMs);
  return results.slice(0, maxFiles);
}

interface MutableBucket {
  sessions: Set<string>;
  messages: number;
  inputTokens: number;
  outputTokens: number;
  cacheReadTokens: number;
  cacheCreationTokens: number;
  estimatedUsd: number;
  modelTokens: Map<string, number>;
  repos: Map<string, { path?: string; sessions: Set<string>; tokens: number; usd: number }>;
}

function makeBucket(): MutableBucket {
  return {
    sessions: new Set(),
    messages: 0,
    inputTokens: 0,
    outputTokens: 0,
    cacheReadTokens: 0,
    cacheCreationTokens: 0,
    estimatedUsd: 0,
    modelTokens: new Map(),
    repos: new Map(),
  };
}

function addRepoActivity(
  bucket: MutableBucket,
  repoName: string | null,
  repoPath: string | undefined,
  sessionId: string,
  tokens: number,
  usd: number,
) {
  if (!repoName || tokens <= 0) return;
  let r = bucket.repos.get(repoName);
  if (!r) {
    r = { path: repoPath, sessions: new Set(), tokens: 0, usd: 0 };
    bucket.repos.set(repoName, r);
  }
  r.sessions.add(sessionId);
  r.tokens += tokens;
  r.usd += usd;
  if (!r.path && repoPath) r.path = repoPath;
}

function finalizeBucket(b: MutableBucket): AgentWindowStats {
  const totalTokens = b.inputTokens + b.outputTokens + b.cacheReadTokens + b.cacheCreationTokens;
  const promptTotal = b.inputTokens + b.cacheReadTokens + b.cacheCreationTokens;
  const cacheHitPercent = promptTotal > 0 ? (b.cacheReadTokens / promptTotal) * 100 : 0;
  let topModel: string | null = null;
  let topModelTokens = -1;
  for (const [model, tok] of b.modelTokens.entries()) {
    if (tok > topModelTokens) {
      topModelTokens = tok;
      topModel = model;
    }
  }
  const repos: RepoStat[] = Array.from(b.repos.entries())
    .map(([name, info]) => ({
      name,
      path: info.path,
      sessions: info.sessions.size,
      tokens: info.tokens,
      estimatedUsd: info.usd,
    }))
    .sort((a, b) => b.tokens - a.tokens)
    .slice(0, 8);

  return {
    sessions: b.sessions.size,
    messages: b.messages,
    inputTokens: b.inputTokens,
    outputTokens: b.outputTokens,
    cacheReadTokens: b.cacheReadTokens,
    cacheCreationTokens: b.cacheCreationTokens,
    totalTokens,
    cacheHitPercent,
    estimatedUsd: b.estimatedUsd,
    topModel,
    repos,
  };
}

/**
 * Fallback extractor for oversized Claude Code JSONL lines (>256 KB, e.g. containing large
 * tool payloads or base64 screenshots) using only the small head + tail slices so V8 heap
 * stays strictly bounded in O(1) RAM.
 */
function extractUsageFromOversizedLine(
  head: string,
  tail: string,
  file: string,
  lineIdx: number,
  fallbackCwd: string | undefined,
  cut7d: number,
): { msgId: string; summary: CachedMessageSummary } | null {
  const combined = `${head}\n${tail}`;
  if (!combined.includes('"usage"')) return null;

  const usageIdx = tail.lastIndexOf('"usage"');
  const searchSrc = usageIdx >= 0 ? tail.slice(usageIdx) : head.slice(Math.max(0, head.lastIndexOf('"usage"')));
  const braceStart = searchSrc.indexOf("{");
  if (braceStart < 0) return null;
  let depth = 0;
  let braceEnd = -1;
  for (let i = braceStart; i < searchSrc.length; i++) {
    if (searchSrc[i] === "{") depth++;
    else if (searchSrc[i] === "}") {
      depth--;
      if (depth === 0) {
        braceEnd = i;
        break;
      }
    }
  }
  if (braceEnd < 0) return null;

  let usage: Record<string, unknown>;
  try {
    usage = JSON.parse(searchSrc.slice(braceStart, braceEnd + 1)) as Record<string, unknown>;
  } catch {
    return null;
  }

  const tsMatch = /"timestamp"\s*:\s*"([^"]+)"/.exec(combined);
  const ts = tsMatch ? Date.parse(tsMatch[1]) : NaN;
  if (!Number.isFinite(ts) || ts < cut7d) return null;

  const sessionMatch = /"sessionId"\s*:\s*"([^"]+)"/.exec(combined);
  const cwdMatch = /"cwd"\s*:\s*"([^"]+)"/.exec(combined);
  const modelMatch = /"model"\s*:\s*"([^"]+)"/.exec(combined);
  const idMatch = /"id"\s*:\s*"(msg_[^"]+)"/.exec(combined);

  const input = Number(usage.input_tokens) || 0;
  const output = Number(usage.output_tokens) || 0;
  const cacheRead = Number(usage.cache_read_input_tokens) || 0;
  const cacheCreate = Number(usage.cache_creation_input_tokens) || 0;
  if (input + output + cacheRead + cacheCreate <= 0) return null;

  return {
    msgId: idMatch?.[1] || `${file}:${lineIdx}`,
    summary: {
      tsMs: ts,
      sessionId: sessionMatch?.[1] || file,
      model: modelMatch?.[1] || "claude",
      cwd: cwdMatch?.[1] || fallbackCwd,
      messages: 1,
      input,
      output,
      cacheRead,
      cacheCreate,
    },
  };
}

/**
 * Streams a single Claude Code JSONL file in 64 KB chunks using O(1) RAM regardless of file size
 * (handles 150 MB+ files effortlessly within Raycast's 100 MB V8 worker heap limit).
 */
async function streamClaudeFile(
  file: string,
  chunkBuf: Buffer,
  cut7d: number,
): Promise<CachedMessageSummary[]> {
  const openFlags = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0);
  let fh: fs.FileHandle | null = null;
  const perMessage = new Map<string, CachedMessageSummary>();
  let fallbackCwd: string | undefined;

  const upsert = (msgId: string, item: CachedMessageSummary) => {
    const prev = perMessage.get(msgId);
    if (!prev) {
      perMessage.set(msgId, item);
    } else {
      prev.tsMs = Math.max(prev.tsMs, item.tsMs);
      prev.input = Math.max(prev.input, item.input);
      prev.output = Math.max(prev.output, item.output);
      prev.cacheRead = Math.max(prev.cacheRead, item.cacheRead);
      prev.cacheCreate = Math.max(prev.cacheCreate, item.cacheCreate);
      if (!prev.cwd && item.cwd) prev.cwd = item.cwd;
    }
  };

  let lineIdx = 0;
  let lineBuf = "";
  let lineOversized = false;
  let largeHead = "";
  let largeTail = "";

  const processLine = () => {
    const idx = lineIdx++;
    if (lineOversized) {
      if (!fallbackCwd) {
        const m = /"cwd"\s*:\s*"([^"]+)"/.exec(largeHead);
        if (m) fallbackCwd = m[1];
      }
      const extracted = extractUsageFromOversizedLine(largeHead, largeTail, file, idx, fallbackCwd, cut7d);
      if (extracted) upsert(extracted.msgId, extracted.summary);
    } else if (lineBuf.length > 0 && (lineBuf.includes('"usage"') || (!fallbackCwd && lineBuf.includes('"cwd"')))) {
      try {
        const obj = JSON.parse(lineBuf) as Record<string, unknown>;
        if (typeof obj.cwd === "string" && !fallbackCwd) fallbackCwd = obj.cwd;
        const msg = obj.message as Record<string, unknown> | undefined;
        const usage = msg?.usage as Record<string, unknown> | undefined;
        if (usage && typeof usage === "object") {
          const ts = typeof obj.timestamp === "string" ? Date.parse(obj.timestamp) : NaN;
          if (Number.isFinite(ts) && ts >= cut7d) {
            const msgId = typeof msg?.id === "string" && msg.id ? msg.id : `${file}:${idx}`;
            const sessionId = typeof obj.sessionId === "string" && obj.sessionId ? obj.sessionId : file;
            const model = typeof msg?.model === "string" ? msg.model : "claude";
            upsert(msgId, {
              tsMs: ts,
              sessionId,
              model,
              cwd: typeof obj.cwd === "string" ? obj.cwd : fallbackCwd,
              messages: 1,
              input: Number(usage.input_tokens) || 0,
              output: Number(usage.output_tokens) || 0,
              cacheRead: Number(usage.cache_read_input_tokens) || 0,
              cacheCreate: Number(usage.cache_creation_input_tokens) || 0,
            });
          }
        }
      } catch {
        // Ignore malformed JSONL line.
      }
    }
    lineBuf = "";
    lineOversized = false;
    largeHead = "";
    largeTail = "";
  };

  try {
    fh = await fs.open(file, openFlags);
    const st = await fh.stat();
    if (!st.isFile() || st.size === 0) return [];
    if (process.platform !== "win32" && typeof process.getuid === "function" && st.uid !== process.getuid()) {
      return [];
    }

    const decoder = new StringDecoder("utf8");
    const feedChunk = (chunk: string) => {
      let pos = 0;
      for (;;) {
        const nl = chunk.indexOf("\n", pos);
        const seg = nl === -1 ? chunk.slice(pos) : chunk.slice(pos, nl);

        if (lineOversized) {
          if (largeHead.length < LARGE_LINE_HEAD_CHARS) {
            largeHead += seg.slice(0, LARGE_LINE_HEAD_CHARS - largeHead.length);
          }
          if (seg.length >= LARGE_LINE_TAIL_CHARS) {
            largeTail = seg.slice(seg.length - LARGE_LINE_TAIL_CHARS);
          } else {
            largeTail = (largeTail + seg).slice(-LARGE_LINE_TAIL_CHARS);
          }
        } else if (lineBuf.length + seg.length > MAX_BUFFERED_LINE_CHARS) {
          lineOversized = true;
          largeHead = (lineBuf + seg).slice(0, LARGE_LINE_HEAD_CHARS);
          largeTail = (lineBuf.slice(-LARGE_LINE_TAIL_CHARS) + seg).slice(-LARGE_LINE_TAIL_CHARS);
          lineBuf = "";
        } else {
          lineBuf += seg;
        }

        if (nl === -1) break;
        processLine();
        pos = nl + 1;
      }
    };

    let offset = 0;
    for (;;) {
      const { bytesRead } = await fh.read(chunkBuf, 0, STREAM_CHUNK_BYTES, offset);
      if (bytesRead === 0) {
        const trailing = decoder.end();
        if (trailing.length > 0) feedChunk(trailing);
        break;
      }
      offset += bytesRead;
      feedChunk(decoder.write(chunkBuf.subarray(0, bytesRead)));
    }
    if (lineBuf.length > 0 || lineOversized) {
      processLine();
    }
  } catch {
    return [];
  } finally {
    await fh?.close().catch(() => undefined);
  }

  // Collapse per-message entries into hourly buckets per (sessionId, model, cwd) so a 143 MB
  // session with 10,000+ messages compacts to a handful of tiny cacheable records.
  const rolled = new Map<string, CachedMessageSummary>();
  for (const m of perMessage.values()) {
    const hourTs = Math.floor(m.tsMs / 3_600_000) * 3_600_000;
    const key = `${hourTs}|${m.sessionId}|${m.model}|${m.cwd ?? ""}`;
    const prev = rolled.get(key);
    if (!prev) {
      rolled.set(key, { ...m, tsMs: m.tsMs });
    } else {
      prev.tsMs = Math.max(prev.tsMs, m.tsMs);
      prev.messages += m.messages;
      prev.input += m.input;
      prev.output += m.output;
      prev.cacheRead += m.cacheRead;
      prev.cacheCreate += m.cacheCreate;
    }
  }
  return Array.from(rolled.values());
}

export async function scanClaudeCodeDir(
  rootDir: string,
  now = new Date(),
  cache?: DiskCache,
): Promise<{ last24h: AgentWindowStats; last7d: AgentWindowStats; cacheDirty: boolean }> {
  const nowMs = now.getTime();
  const cut7d = nowMs - WEEK_MS;
  const cut24h = nowMs - DAY_MS;
  const files = await collectRecentJsonl(rootDir, cut7d, MAX_FILES_PER_ROOT, true);
  const b24 = makeBucket();
  const b7 = makeBucket();
  const sharedChunk = Buffer.allocUnsafe(STREAM_CHUNK_BYTES);
  let cacheDirty = false;

  for (const { file, mtimeMs, size } of files) {
    const cacheKey = `claude::${file}`;
    const cached = cache?.files[cacheKey];
    let items: CachedMessageSummary[];

    if (cached && cached.mtimeMs === mtimeMs && cached.size === size) {
      items = cached.items;
    } else {
      items = await streamClaudeFile(file, sharedChunk, cut7d);
      if (cache) {
        cache.files[cacheKey] = { mtimeMs, size, items };
        cacheDirty = true;
      }
    }

    for (const m of items) {
      if (m.tsMs < cut7d) continue;
      const price = claudeModelPricePerMillion(m.model);
      const usd =
        (m.input * price.input +
          m.output * price.output +
          m.cacheRead * price.cacheRead +
          m.cacheCreate * price.cacheCreate) /
        1_000_000;
      const total = m.input + m.output + m.cacheRead + m.cacheCreate;
      const repoName = cleanRepoName(m.cwd);

      const targets = m.tsMs >= cut24h ? [b7, b24] : [b7];
      for (const b of targets) {
        b.sessions.add(m.sessionId);
        b.messages += m.messages || 1;
        b.inputTokens += m.input;
        b.outputTokens += m.output;
        b.cacheReadTokens += m.cacheRead;
        b.cacheCreationTokens += m.cacheCreate;
        b.estimatedUsd += usd;
        b.modelTokens.set(price.display, (b.modelTokens.get(price.display) ?? 0) + total);
        addRepoActivity(b, repoName, m.cwd, m.sessionId, total, usd);
      }
    }
  }

  return { last24h: finalizeBucket(b24), last7d: finalizeBucket(b7), cacheDirty };
}

function parseCodexTokenLine(line: string): {
  tsMs: number | null;
  input: number;
  cached: number;
  output: number;
} | null {
  if (!line.includes("token_count") || !line.includes("total_token_usage")) return null;
  try {
    const obj = JSON.parse(line) as Record<string, unknown>;
    const payload = obj.payload as Record<string, unknown> | undefined;
    if (payload?.type !== "token_count") return null;
    const info = payload.info as Record<string, unknown> | undefined;
    const totals = info?.total_token_usage as Record<string, unknown> | undefined;
    if (!totals) return null;
    const rawInput = Math.max(0, Number(totals.input_tokens) || 0);
    const cached = Math.max(0, Number(totals.cached_input_tokens) || 0);
    // OpenAI's `output_tokens` already includes `reasoning_output_tokens` (matches Rust & Swift scanners).
    const output = Math.max(0, Number(totals.output_tokens) || 0);
    const uncachedInput = Math.max(0, rawInput - cached);
    const tsMs = typeof obj.timestamp === "string" ? Date.parse(obj.timestamp) : NaN;
    return { tsMs: Number.isFinite(tsMs) ? tsMs : null, input: uncachedInput, cached, output };
  } catch {
    return null;
  }
}

async function scanSingleCodexFile(
  file: string,
  headBuf: Buffer,
  tailBuf: Buffer,
): Promise<CachedMessageSummary[]> {
  const openFlags = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0);
  let fh: fs.FileHandle | null = null;
  try {
    fh = await fs.open(file, openFlags);
    const st = await fh.stat();
    if (!st.isFile() || st.size === 0) return [];
    if (process.platform !== "win32" && typeof process.getuid === "function" && st.uid !== process.getuid()) {
      return [];
    }

    const headLen = Math.min(st.size, CODEX_HEAD_BYTES);
    await fh.read(headBuf, 0, headLen, 0);
    const headLines = headBuf.toString("utf8", 0, headLen).split("\n");

    let sessionId = path.basename(file, ".jsonl");
    let cwd: string | undefined;
    let model = "gpt-5-codex";
    let sessionTsMs = st.mtimeMs;

    for (const line of headLines) {
      if (!line.includes("session_meta") && !line.includes("turn_context")) continue;
      try {
        const obj = JSON.parse(line) as Record<string, unknown>;
        const payload = obj.payload as Record<string, unknown> | undefined;
        if (obj.type === "session_meta" && payload) {
          if (typeof payload.id === "string" && payload.id) sessionId = payload.id;
          if (typeof payload.cwd === "string" && payload.cwd) cwd = payload.cwd;
          const parsedTs = typeof payload.timestamp === "string" ? Date.parse(payload.timestamp) : NaN;
          if (Number.isFinite(parsedTs)) sessionTsMs = parsedTs;
        } else if (obj.type === "turn_context" && payload) {
          if (!cwd && typeof payload.cwd === "string" && payload.cwd) cwd = payload.cwd;
          if (typeof payload.model === "string" && payload.model) model = payload.model;
        }
      } catch {
        // Ignore partial trailing line in head chunk.
      }
    }

    let tokenStat: ReturnType<typeof parseCodexTokenLine> = null;
    for (const tailSize of [CODEX_TAIL_BYTES, CODEX_TAIL_FALLBACK_BYTES]) {
      const readLen = Math.min(st.size, tailSize);
      const offset = Math.max(0, st.size - readLen);
      const buf = readLen <= tailBuf.length ? tailBuf : Buffer.allocUnsafe(readLen);
      await fh.read(buf, 0, readLen, offset);
      const tailLines = buf.toString("utf8", 0, readLen).split("\n");
      for (let i = tailLines.length - 1; i >= 0; i--) {
        tokenStat = parseCodexTokenLine(tailLines[i]);
        if (tokenStat) break;
      }
      if (tokenStat || readLen >= st.size) break;
    }

    if (!tokenStat) return [];
    return [
      {
        tsMs: tokenStat.tsMs ?? Math.max(sessionTsMs, st.mtimeMs),
        sessionId,
        model,
        cwd,
        messages: 1,
        input: tokenStat.input,
        output: tokenStat.output,
        cacheRead: tokenStat.cached,
        cacheCreate: 0,
      },
    ];
  } catch {
    return [];
  } finally {
    await fh?.close().catch(() => undefined);
  }
}

export async function scanCodexLocalDir(
  rootDir: string,
  now = new Date(),
  cache?: DiskCache,
): Promise<{ last24h: AgentWindowStats; last7d: AgentWindowStats; cacheDirty: boolean }> {
  const nowMs = now.getTime();
  const cut7d = nowMs - WEEK_MS;
  const cut24h = nowMs - DAY_MS;
  const files = await collectRecentJsonl(rootDir, cut7d, MAX_FILES_PER_ROOT, true);
  const b24 = makeBucket();
  const b7 = makeBucket();
  const sharedHead = Buffer.allocUnsafe(CODEX_HEAD_BYTES);
  const sharedTail = Buffer.allocUnsafe(CODEX_TAIL_BYTES);
  let cacheDirty = false;

  for (const { file, mtimeMs, size } of files) {
    const cacheKey = `codex::${file}`;
    const cached = cache?.files[cacheKey];
    let items: CachedMessageSummary[];

    if (cached && cached.mtimeMs === mtimeMs && cached.size === size) {
      items = cached.items;
    } else {
      items = await scanSingleCodexFile(file, sharedHead, sharedTail);
      if (cache) {
        cache.files[cacheKey] = { mtimeMs, size, items };
        cacheDirty = true;
      }
    }

    for (const m of items) {
      if (m.tsMs < cut7d) continue;
      const price = codexModelPricePerMillion(m.model);
      const usd =
        (m.input * price.input + m.output * price.output + m.cacheRead * price.cacheRead) / 1_000_000;
      const total = m.input + m.output + m.cacheRead;
      const repoName = cleanRepoName(m.cwd);
      const targets = m.tsMs >= cut24h ? [b7, b24] : [b7];

      for (const b of targets) {
        b.sessions.add(m.sessionId);
        b.messages += m.messages || 1;
        b.inputTokens += m.input;
        b.outputTokens += m.output;
        b.cacheReadTokens += m.cacheRead;
        b.estimatedUsd += usd;
        b.modelTokens.set(price.display, (b.modelTokens.get(price.display) ?? 0) + total);
        addRepoActivity(b, repoName, m.cwd, m.sessionId, total, usd);
      }
    }
  }

  return { last24h: finalizeBucket(b24), last7d: finalizeBucket(b7), cacheDirty };
}

function mergeWindows(a: AgentWindowStats, b: AgentWindowStats): AgentWindowStats {
  const inputTokens = a.inputTokens + b.inputTokens;
  const outputTokens = a.outputTokens + b.outputTokens;
  const cacheReadTokens = a.cacheReadTokens + b.cacheReadTokens;
  const cacheCreationTokens = a.cacheCreationTokens + b.cacheCreationTokens;
  const totalTokens = inputTokens + outputTokens + cacheReadTokens + cacheCreationTokens;
  const promptTotal = inputTokens + cacheReadTokens + cacheCreationTokens;
  const cacheHitPercent = promptTotal > 0 ? (cacheReadTokens / promptTotal) * 100 : 0;

  const repoMap = new Map<string, RepoStat>();
  for (const r of [...a.repos, ...b.repos]) {
    const prev = repoMap.get(r.name);
    if (!prev) {
      repoMap.set(r.name, { ...r });
    } else {
      prev.sessions += r.sessions;
      prev.tokens += r.tokens;
      prev.estimatedUsd += r.estimatedUsd;
      if (!prev.path && r.path) prev.path = r.path;
    }
  }
  const repos = Array.from(repoMap.values())
    .sort((x, y) => y.tokens - x.tokens)
    .slice(0, 8);

  return {
    sessions: a.sessions + b.sessions,
    messages: a.messages + b.messages,
    inputTokens,
    outputTokens,
    cacheReadTokens,
    cacheCreationTokens,
    totalTokens,
    cacheHitPercent,
    estimatedUsd: a.estimatedUsd + b.estimatedUsd,
    topModel: a.totalTokens >= b.totalTokens ? a.topModel ?? b.topModel : b.topModel ?? a.topModel,
    repos,
  };
}

const MAX_GEMINI_JSON_BYTES = 16 * 1024 * 1024;
const MAX_OPENCODE_JSON_BYTES = 2 * 1024 * 1024;

function geminiModelPricePerMillion(model: string): {
  display: string;
  input: number;
  output: number;
  cacheRead: number;
} {
  const m = model.toLowerCase();
  if (m.includes("flash-lite")) return { display: "Gemini Flash-Lite", input: 0.075, output: 0.3, cacheRead: 0.02 };
  if (m.includes("flash")) return { display: "Gemini Flash", input: 0.15, output: 0.6, cacheRead: 0.0375 };
  if (m.includes("gemini-3") || m.includes("3.")) return { display: "Gemini 3 Pro", input: 2.0, output: 12.0, cacheRead: 0.5 };
  return { display: "Gemini Pro", input: 1.25, output: 10.0, cacheRead: 0.31 };
}

function genericModelPricePerMillion(model: string): {
  display: string;
  input: number;
  output: number;
  cacheRead: number;
  cacheCreate: number;
} {
  const m = model.toLowerCase();
  if (m.includes("opus")) return { display: model, input: 5, output: 25, cacheRead: 0.5, cacheCreate: 6.25 };
  if (m.includes("sonnet")) return { display: model, input: 3, output: 15, cacheRead: 0.3, cacheCreate: 3.75 };
  if (m.includes("haiku")) return { display: model, input: 1, output: 5, cacheRead: 0.1, cacheCreate: 1.25 };
  if (m.includes("flash")) return { display: model, input: 0.15, output: 0.6, cacheRead: 0.0375, cacheCreate: 0.15 };
  if (m.includes("gemini")) return { display: model, input: 1.25, output: 10, cacheRead: 0.31, cacheCreate: 1.25 };
  if (m.includes("mini") || m.includes("nano")) return { display: model, input: 0.4, output: 1.6, cacheRead: 0.1, cacheCreate: 0.4 };
  return { display: model || "OpenCode", input: 2.5, output: 10, cacheRead: 0.25, cacheCreate: 2.5 };
}

async function safeReadBoundedUtf8(file: string, maxBytes: number): Promise<string | null> {
  const openFlags = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0);
  let fh: fs.FileHandle | null = null;
  try {
    fh = await fs.open(file, openFlags);
    const st = await fh.stat();
    if (!st.isFile() || st.size <= 0 || st.size > maxBytes) return null;
    if (process.platform !== "win32" && typeof process.getuid === "function" && st.uid !== process.getuid()) {
      return null;
    }
    const buf = Buffer.allocUnsafe(st.size);
    let offset = 0;
    while (offset < st.size) {
      const { bytesRead } = await fh.read(buf, offset, st.size - offset, null);
      if (bytesRead <= 0) break;
      offset += bytesRead;
    }
    return buf.toString("utf8", 0, offset);
  } catch {
    return null;
  } finally {
    await fh?.close().catch(() => undefined);
  }
}

async function collectMatchingFiles(
  rootDir: string,
  cutoffMs: number,
  maxFiles: number,
  maxDepth: number,
  predicate: (filePath: string, name: string) => boolean,
): Promise<Array<{ file: string; mtimeMs: number; size: number }>> {
  const results: Array<{ file: string; mtimeMs: number; size: number }> = [];
  const rootStat = await fs.lstat(rootDir).catch(() => null);
  if (!rootStat || rootStat.isSymbolicLink() || !rootStat.isDirectory()) return results;

  const walk = async (dir: string, depth: number): Promise<void> => {
    if (depth > maxDepth || results.length >= maxFiles) return;
    const entries = await fs.readdir(dir).catch(() => [] as string[]);
    for (const name of entries) {
      if (results.length >= maxFiles) break;
      const full = path.join(dir, name);
      const st = await fs.lstat(full).catch(() => null);
      if (!st || st.isSymbolicLink()) continue;
      if (st.isDirectory()) {
        await walk(full, depth + 1);
      } else if (st.isFile() && st.mtimeMs >= cutoffMs - 3_600_000 && predicate(full, name)) {
        results.push({ file: full, mtimeMs: st.mtimeMs, size: st.size });
      }
    }
  };
  await walk(rootDir, 0);
  return results;
}

function isHexHashName(s: string): boolean {
  return s.length >= 16 && /^[0-9a-fA-F]+$/.test(s);
}

async function scanSingleGeminiFile(file: string, fallbackMs: number): Promise<CachedMessageSummary[]> {
  const raw = await safeReadBoundedUtf8(file, MAX_GEMINI_JSON_BYTES);
  if (!raw) return [];
  const defaultSid = path.basename(file, path.extname(file));
  const parentName = path.basename(path.dirname(path.dirname(file)));
  const fallbackCwd = isHexHashName(parentName) ? undefined : parentName;
  const seenIds = new Set<string>();
  const out: CachedMessageSummary[] = [];

  const pushMsg = (
    msg: Record<string, unknown>,
    sid: string,
    cwd: string | undefined,
    defaultTs: number,
  ): void => {
    const kind = String(msg.type ?? msg.role ?? "").toLowerCase();
    if (kind === "user" || kind === "system") return;
    const tok = msg.tokens as Record<string, unknown> | undefined;
    if (!tok || typeof tok !== "object") return;
    const rawIn = Math.max(0, Number(tok.input) || 0);
    const cached = Math.max(Math.max(0, Number(tok.cached) || 0), Math.max(0, Number(tok.cacheRead) || 0));
    const uncached = Math.max(0, rawIn - cached);
    const rawOut = Math.max(0, Number(tok.output) || 0);
    const thoughts = Math.max(Math.max(0, Number(tok.thoughts) || 0), Math.max(0, Number(tok.thought) || 0));
    const output = rawOut + thoughts;
    if (uncached + cached + output <= 0) return;
    const id = typeof msg.id === "string" && msg.id ? msg.id : "";
    if (id) {
      if (seenIds.has(id)) return;
      seenIds.add(id);
    }
    const parsedTs = typeof msg.timestamp === "string" ? Date.parse(msg.timestamp) : NaN;
    out.push({
      tsMs: Number.isFinite(parsedTs) ? parsedTs : defaultTs,
      sessionId: sid,
      model: typeof msg.model === "string" && msg.model ? msg.model : "gemini-2.5-pro",
      cwd: typeof msg.cwd === "string" && msg.cwd ? msg.cwd : cwd,
      messages: 1,
      input: uncached,
      output,
      cacheRead: cached,
      cacheCreate: 0,
    });
  };

  if (file.endsWith(".jsonl")) {
    let sid = defaultSid;
    let cwd = fallbackCwd;
    for (const line of raw.split("\n")) {
      if (line.length < 16 || (!line.includes("tokens") && !line.includes("sessionId") && !line.includes("cwd"))) {
        continue;
      }
      try {
        const obj = JSON.parse(line) as Record<string, unknown>;
        if (typeof obj.sessionId === "string" && obj.sessionId) sid = obj.sessionId;
        if (typeof obj.cwd === "string" && obj.cwd) cwd = obj.cwd;
        pushMsg(obj, sid, cwd, fallbackMs);
      } catch {
        // skip malformed line
      }
    }
    return out;
  }

  try {
    const obj = JSON.parse(raw) as Record<string, unknown>;
    const sid = typeof obj.sessionId === "string" && obj.sessionId ? obj.sessionId : defaultSid;
    const startTs = typeof obj.startTime === "string" ? Date.parse(obj.startTime) : NaN;
    const defaultTs = Number.isFinite(startTs) ? startTs : fallbackMs;
    const cwd =
      (typeof obj.cwd === "string" && obj.cwd) ||
      (typeof obj.projectRoot === "string" && obj.projectRoot) ||
      fallbackCwd;
    if (Array.isArray(obj.messages)) {
      for (const m of obj.messages) {
        if (m && typeof m === "object") pushMsg(m as Record<string, unknown>, sid, cwd, defaultTs);
      }
    }
  } catch {
    return [];
  }
  return out;
}

export async function scanGeminiCliDir(
  rootDir: string,
  now = new Date(),
  cache?: DiskCache,
): Promise<{ last24h: AgentWindowStats; last7d: AgentWindowStats; cacheDirty: boolean }> {
  const nowMs = now.getTime();
  const cut7d = nowMs - WEEK_MS;
  const cut24h = nowMs - DAY_MS;
  const files = await collectMatchingFiles(
    rootDir,
    cut7d,
    2_000,
    4,
    (full, name) =>
      path.basename(path.dirname(full)) === "chats" &&
      name.startsWith("session-") &&
      (name.endsWith(".json") || name.endsWith(".jsonl")),
  );
  const b24 = makeBucket();
  const b7 = makeBucket();
  let cacheDirty = false;

  for (const { file, mtimeMs, size } of files) {
    const cacheKey = `gemini::${file}`;
    const cached = cache?.files[cacheKey];
    let items: CachedMessageSummary[];
    if (cached && cached.mtimeMs === mtimeMs && cached.size === size) {
      items = cached.items;
    } else {
      items = await scanSingleGeminiFile(file, mtimeMs);
      if (cache) {
        cache.files[cacheKey] = { mtimeMs, size, items };
        cacheDirty = true;
      }
    }
    for (const m of items) {
      if (m.tsMs < cut7d) continue;
      const price = geminiModelPricePerMillion(m.model);
      const usd = (m.input * price.input + m.output * price.output + m.cacheRead * price.cacheRead) / 1_000_000;
      const total = m.input + m.output + m.cacheRead;
      const repoName = cleanRepoName(m.cwd);
      const targets = m.tsMs >= cut24h ? [b7, b24] : [b7];
      for (const b of targets) {
        b.sessions.add(m.sessionId);
        b.messages += m.messages || 1;
        b.inputTokens += m.input;
        b.outputTokens += m.output;
        b.cacheReadTokens += m.cacheRead;
        b.estimatedUsd += usd;
        b.modelTokens.set(price.display, (b.modelTokens.get(price.display) ?? 0) + total);
        addRepoActivity(b, repoName, m.cwd, m.sessionId, total, usd);
      }
    }
  }
  return { last24h: finalizeBucket(b24), last7d: finalizeBucket(b7), cacheDirty };
}

async function scanSingleOpenCodeFile(file: string, fallbackMs: number): Promise<CachedMessageSummary[]> {
  const raw = await safeReadBoundedUtf8(file, MAX_OPENCODE_JSON_BYTES);
  if (!raw || !raw.includes('"tokens"')) return [];
  try {
    const msg = JSON.parse(raw) as Record<string, unknown>;
    if (typeof msg.role === "string" && msg.role.toLowerCase() !== "assistant") return [];
    const tok = msg.tokens as Record<string, unknown> | undefined;
    if (!tok || typeof tok !== "object") return [];
    const input = Math.max(0, Number(tok.input) || 0);
    const output = Math.max(0, Number(tok.output) || 0) + Math.max(0, Number(tok.reasoning) || 0);
    const cacheObj = tok.cache as Record<string, unknown> | undefined;
    const cacheRead = Math.max(0, Number(cacheObj?.read) || 0);
    const cacheCreate = Math.max(0, Number(cacheObj?.write) || 0);
    if (input + output + cacheRead + cacheCreate <= 0) return [];
    const timeObj = msg.time as Record<string, unknown> | undefined;
    const rawTs = timeObj?.completed ?? timeObj?.created;
    let tsMs = fallbackMs;
    if (typeof rawTs === "number" && Number.isFinite(rawTs)) {
      tsMs = rawTs > 1e10 ? rawTs : rawTs * 1000;
    } else if (typeof rawTs === "string") {
      const p = Date.parse(rawTs);
      if (Number.isFinite(p)) tsMs = p;
    }
    const pathObj = msg.path as Record<string, unknown> | undefined;
    const cwd =
      (typeof pathObj?.cwd === "string" && pathObj.cwd) ||
      (typeof pathObj?.root === "string" && pathObj.root) ||
      undefined;
    const sid =
      (typeof msg.sessionID === "string" && msg.sessionID) ||
      (typeof msg.sessionId === "string" && msg.sessionId) ||
      path.basename(path.dirname(file));
    const model =
      (typeof msg.modelID === "string" && msg.modelID) ||
      (typeof msg.model === "string" && msg.model) ||
      "opencode";
    return [
      {
        tsMs,
        sessionId: sid,
        model,
        cwd,
        messages: 1,
        input,
        output,
        cacheRead,
        cacheCreate,
      },
    ];
  } catch {
    return [];
  }
}

export async function scanOpenCodeDir(
  rootDir: string,
  now = new Date(),
  cache?: DiskCache,
): Promise<{ last24h: AgentWindowStats; last7d: AgentWindowStats; cacheDirty: boolean }> {
  const nowMs = now.getTime();
  const cut7d = nowMs - WEEK_MS;
  const cut24h = nowMs - DAY_MS;
  const files = await collectMatchingFiles(rootDir, cut7d, 4_000, 4, (_full, name) => name.endsWith(".json"));
  const b24 = makeBucket();
  const b7 = makeBucket();
  let cacheDirty = false;

  for (const { file, mtimeMs, size } of files) {
    const cacheKey = `opencode::${file}`;
    const cached = cache?.files[cacheKey];
    let items: CachedMessageSummary[];
    if (cached && cached.mtimeMs === mtimeMs && cached.size === size) {
      items = cached.items;
    } else {
      items = await scanSingleOpenCodeFile(file, mtimeMs);
      if (cache) {
        cache.files[cacheKey] = { mtimeMs, size, items };
        cacheDirty = true;
      }
    }
    for (const m of items) {
      if (m.tsMs < cut7d) continue;
      const price = genericModelPricePerMillion(m.model);
      const usd =
        (m.input * price.input +
          m.output * price.output +
          m.cacheRead * price.cacheRead +
          m.cacheCreate * price.cacheCreate) /
        1_000_000;
      const total = m.input + m.output + m.cacheRead + m.cacheCreate;
      const repoName = cleanRepoName(m.cwd);
      const targets = m.tsMs >= cut24h ? [b7, b24] : [b7];
      for (const b of targets) {
        b.sessions.add(m.sessionId);
        b.messages += m.messages || 1;
        b.inputTokens += m.input;
        b.outputTokens += m.output;
        b.cacheReadTokens += m.cacheRead;
        b.cacheCreationTokens += m.cacheCreate;
        b.estimatedUsd += usd;
        b.modelTokens.set(price.display, (b.modelTokens.get(price.display) ?? 0) + total);
        addRepoActivity(b, repoName, m.cwd, m.sessionId, total, usd);
      }
    }
  }
  return { last24h: finalizeBucket(b24), last7d: finalizeBucket(b7), cacheDirty };
}

function defaultOpenCodeMessageDir(home: string): string {
  if (process.env.XDG_DATA_HOME) {
    return path.join(process.env.XDG_DATA_HOME, "opencode", "storage", "message");
  }
  if (process.platform === "win32" && process.env.LOCALAPPDATA) {
    return path.join(process.env.LOCALAPPDATA, "opencode", "storage", "message");
  }
  return path.join(home, ".local", "share", "opencode", "storage", "message");
}

export async function loadLocalAgentSummary(now = new Date()): Promise<LocalAgentSummary> {
  const home = os.homedir();
  const claudeDir = path.join(home, ".claude", "projects");
  const codexDir = path.join(home, ".codex", "sessions");
  const geminiDir = path.join(home, ".gemini", "tmp");
  const openCodeDir = defaultOpenCodeMessageDir(home);
  const cachePath = defaultCachePath();
  const cache = await readDiskCache(cachePath);

  const fallbackEmpty = () => ({ last24h: emptyWindow(), last7d: emptyWindow(), cacheDirty: false });
  // Run sequentially to keep peak V8 heap strictly bounded inside Raycast's 100 MB worker.
  const claude = await scanClaudeCodeDir(claudeDir, now, cache).catch(fallbackEmpty);
  const codex = await scanCodexLocalDir(codexDir, now, cache).catch(fallbackEmpty);
  const gemini = await scanGeminiCliDir(geminiDir, now, cache).catch(fallbackEmpty);
  const opencode = await scanOpenCodeDir(openCodeDir, now, cache).catch(fallbackEmpty);

  if (claude.cacheDirty || codex.cacheDirty || gemini.cacheDirty || opencode.cacheDirty) {
    await writeDiskCache(cachePath, cache);
  }

  const combined24h = mergeWindows(
    mergeWindows(claude.last24h, codex.last24h),
    mergeWindows(gemini.last24h, opencode.last24h),
  );
  const combined7d = mergeWindows(
    mergeWindows(claude.last7d, codex.last7d),
    mergeWindows(gemini.last7d, opencode.last7d),
  );
  return {
    claude24h: claude.last24h,
    claude7d: claude.last7d,
    codex24h: codex.last24h,
    codex7d: codex.last7d,
    gemini24h: gemini.last24h,
    gemini7d: gemini.last7d,
    opencode24h: opencode.last24h,
    opencode7d: opencode.last7d,
    combined24h,
    combined7d,
    hasActivity: combined7d.sessions > 0 || combined7d.totalTokens > 0,
  };
}
