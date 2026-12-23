import { constants as fsConstants } from "node:fs";
import fs from "node:fs/promises";
import os from "node:os";
import path from "node:path";
import { StringDecoder } from "node:string_decoder";
import {
  PROVIDER_META,
  PROVIDER_ORDER,
  clampPercent,
  cleanText,
  paceNoteForLimit,
  shortBucketLabel,
} from "./format";
import type {
  CreditBalance,
  DashboardData,
  GaugeSummary,
  HeadroomCandidate,
  ManualResetVoucher,
  ProviderAccount,
  ProviderId,
  TrendPoint,
  UpcomingEvent,
  UsageLimit,
} from "./types";

const MAX_HISTORY_BYTES = 128 * 1024 * 1024;
const MAX_WIDGET_SNAPSHOT_BYTES = 512 * 1024;
const MAX_SINGLE_RECORD_BYTES = 512 * 1024;
const MAX_ACCOUNTS = 256;
const MAX_TREND_POINTS = 20_000;
const STREAM_CHUNK_BYTES = 64 * 1024;
const APPLE_REF_EPOCH_SEC = 978_307_200;
const STALE_MINUTES = 60;
const GAP_BREAK_MS = 6 * 60 * 60 * 1000;

interface RawWidgetRow {
  id?: string;
  provider?: string;
  title?: string;
  bucketLabel?: string;
  usedPercent?: number;
  resetsAt?: string | number | null;
}

interface RawSnapshotEvent {
  id?: string;
  provider?: string;
  title?: string;
  detail?: string;
  date?: string | number;
  kind?: string;
}

interface RawWidgetSnapshot {
  rows?: RawWidgetRow[];
  upcomingEvents?: RawSnapshotEvent[];
  updatedAt?: string | number;
}

function isProviderId(value: unknown): value is ProviderId {
  return value === "claude" || value === "codex" || value === "gemini" || value === "amp" || value === "grok";
}

export function parsePulsarDate(value: unknown): Date | null {
  if (typeof value === "number" && Number.isFinite(value)) {
    // Swift JSONEncoder defaults to seconds since Jan 1, 2001 (Apple Reference Date).
    const ms =
      value > 1e12 ? value : value > 1.5e9 ? value * 1000 : Math.round((value + APPLE_REF_EPOCH_SEC) * 1000);
    const d = new Date(ms);
    const year = d.getUTCFullYear();
    return year >= 2001 && year <= 2200 ? d : null;
  }
  if (typeof value === "string" && value.trim().length > 0) {
    const d = new Date(value);
    if (Number.isNaN(d.getTime())) return null;
    const year = d.getUTCFullYear();
    return year >= 2001 && year <= 2200 ? d : null;
  }
  return null;
}

function canonicalAccountKey(provider: ProviderId, rawId: unknown): string {
  const indexMap: Record<ProviderId, number> = { claude: 1, codex: 2, amp: 3, gemini: 4, grok: 5 };
  const primaryUuid = `00000000-0000-4000-8000-${String(indexMap[provider]).padStart(12, "0")}`;
  const s = typeof rawId === "string" ? rawId.trim() : "";
  if (!s || s === provider || s.toLowerCase() === primaryUuid) return "";
  return s;
}

function mondayKey(date: Date): string {
  const d = new Date(date.getFullYear(), date.getMonth(), date.getDate());
  const day = d.getDay();
  const offset = (day + 6) % 7;
  d.setDate(d.getDate() - offset);
  const y = d.getFullYear();
  const m = String(d.getMonth() + 1).padStart(2, "0");
  const dd = String(d.getDate()).padStart(2, "0");
  return `${y}-${m}-${dd}`;
}

export function defaultHistoryCandidates(): string[] {
  const home = os.homedir();
  const platform = process.platform;
  if (platform === "darwin") {
    return [
      path.join(home, "Library", "Application Support", "AI Bar", "usage-history.json"),
      path.join(home, "Library", "Application Support", "com.taylor.aibar.desktop", "usage-history.json"),
    ];
  }
  if (platform === "win32") {
    const appData = process.env.APPDATA || path.join(home, "AppData", "Roaming");
    return [path.join(appData, "com.taylor.aibar.desktop", "usage-history.json")];
  }
  const xdg = process.env.XDG_DATA_HOME || path.join(home, ".local", "share");
  return [path.join(xdg, "com.taylor.aibar.desktop", "usage-history.json")];
}

export function defaultWidgetSnapshotCandidates(): string[] {
  const home = os.homedir();
  const out: string[] = [];
  if (process.platform === "darwin") {
    out.push(
      path.join(
        home,
        "Library",
        "Containers",
        "com.taylor.aibar.widget",
        "Data",
        "Library",
        "Application Support",
        "PULSARBAR",
        "widget-snapshot.json",
      ),
      path.join(home, "Library", "Application Support", "com.taylor.aibar.desktop", "latest-snapshot.json"),
    );
  } else if (process.platform === "win32") {
    const appData = process.env.APPDATA || path.join(home, "AppData", "Roaming");
    out.push(path.join(appData, "com.taylor.aibar.desktop", "latest-snapshot.json"));
  } else {
    const xdg = process.env.XDG_DATA_HOME || path.join(home, ".local", "share");
    out.push(path.join(xdg, "com.taylor.aibar.desktop", "latest-snapshot.json"));
  }
  return out;
}

export function defaultWidgetSnapshotPath(): string | null {
  return defaultWidgetSnapshotCandidates()[0] ?? null;
}

async function readFirstWidgetSnapshot(): Promise<{ raw: string; path: string } | null> {
  for (const candidate of defaultWidgetSnapshotCandidates()) {
    const raw = await readRegularFileBounded(candidate, MAX_WIDGET_SNAPSHOT_BYTES);
    if (raw) return { raw, path: candidate };
  }
  return null;
}

async function openRegularFileBounded(filePath: string, maxBytes: number): Promise<{ fh: fs.FileHandle; size: number } | null> {
  let fh: fs.FileHandle | null = null;
  try {
    const flags = fsConstants.O_RDONLY | (fsConstants.O_NOFOLLOW ?? 0) | (fsConstants.O_NONBLOCK ?? 0);
    fh = await fs.open(filePath, flags);
    const st = await fh.stat();
    if (!st.isFile() || st.size > maxBytes) {
      await fh.close().catch(() => undefined);
      return null;
    }
    if (process.platform !== "win32" && typeof process.getuid === "function" && st.uid !== process.getuid()) {
      await fh.close().catch(() => undefined);
      return null;
    }
    return { fh, size: st.size };
  } catch {
    await fh?.close().catch(() => undefined);
    return null;
  }
}

async function readRegularFileBounded(filePath: string, maxBytes: number): Promise<string | null> {
  const opened = await openRegularFileBounded(filePath, maxBytes);
  if (!opened) return null;
  try {
    const buf = Buffer.allocUnsafe(opened.size);
    let offset = 0;
    while (offset < opened.size) {
      const { bytesRead } = await opened.fh.read(buf, offset, opened.size - offset, offset);
      if (bytesRead === 0) break;
      offset += bytesRead;
    }
    return buf.subarray(0, offset).toString("utf8");
  } catch {
    return null;
  } finally {
    await opened.fh.close().catch(() => undefined);
  }
}

function inferWindowMs(title: string): number | null {
  const lower = title.toLowerCase();
  if (lower.includes("5-hour") || lower.includes("5h") || lower.includes("session")) return 5 * 3600 * 1000;
  if (lower.includes("weekly") || lower.includes("7-day")) return 7 * 24 * 3600 * 1000;
  if (lower.includes("daily") || lower.includes("24h")) return 24 * 3600 * 1000;
  return null;
}

function parseWindows(rawWindows: unknown, provider: ProviderId): UsageLimit[] {
  if (!Array.isArray(rawWindows)) return [];
  const limits: UsageLimit[] = [];
  for (let i = 0; i < rawWindows.length; i++) {
    const w = rawWindows[i] as Record<string, unknown> | null;
    if (!w || typeof w !== "object") continue;
    const rawUsed = typeof w.usedPercent === "number" ? w.usedPercent : typeof w.used === "number" ? w.used : NaN;
    if (!Number.isFinite(rawUsed) || rawUsed < 0 || rawUsed > 100) continue;
    const name = cleanText(w.title) || cleanText(w.id) || `Limit ${i + 1}`;
    const usedPercent = clampPercent(rawUsed);
    const resetsAt = parsePulsarDate(w.resetsAt);
    const windowMs =
      typeof w.windowMs === "number" && Number.isFinite(w.windowMs) && w.windowMs > 0
        ? w.windowMs
        : inferWindowMs(name);
    const resetLabel = cleanText(w.resetDescription) || null;
    const isPartnerBucket = provider === "gemini" && !name.toLowerCase().includes("gemini");
    limits.push({
      id: cleanText(w.id) || `${provider}-${i}-${name.toLowerCase().replace(/[^a-z0-9]+/g, "-")}`,
      name,
      shortName: shortBucketLabel(name),
      usedPercent,
      remainingPercent: clampPercent(100 - usedPercent),
      resetsAt,
      windowMs,
      resetLabel,
      isPartnerBucket,
    });
  }
  return limits;
}

function parseCredits(rawCredits: unknown): CreditBalance[] {
  if (!Array.isArray(rawCredits)) return [];
  const out: CreditBalance[] = [];
  for (const item of rawCredits) {
    const c = item as Record<string, unknown> | null;
    if (!c || typeof c !== "object") continue;
    const rawVal = cleanText(c.value ?? c.balance);
    if (!rawVal) continue;
    const suffix = typeof c.enabled === "boolean" ? (c.enabled ? " · On" : " · Off") : "";
    const id = cleanText(c.id);
    const name = id === "individual" || id === "personal" ? "Personal credits" : cleanText(c.title) || "Credits";
    const detail = cleanText(c.detail ?? c.expiry) || null;
    out.push({ name, value: `${rawVal}${suffix}`, detail });
  }
  return out;
}

function parseResets(rawManual: unknown, rawResets: unknown): {
  resetCount: number | null;
  resets: ManualResetVoucher[];
} {
  const resets: ManualResetVoucher[] = [];
  const list = Array.isArray(rawManual) ? rawManual : Array.isArray(rawResets) ? rawResets : [];
  for (const item of list) {
    const r = item as Record<string, unknown> | null;
    if (!r || typeof r !== "object") continue;
    const name = cleanText(r.title) || "Manual reset";
    resets.push({ name, expiresAt: parsePulsarDate(r.expiresAt) });
  }
  const resetCount =
    typeof rawResets === "number" && Number.isFinite(rawResets) ? Math.max(0, Math.round(rawResets)) : null;
  return { resetCount, resets };
}

function buildTrendSeries(rawSamples: { time: number; value: number }[], windowMs: number, nowMs: number): TrendPoint[] {
  const startMs = nowMs - windowMs;
  const filtered = rawSamples
    .filter((p) => p.time >= startMs && p.time <= nowMs + 60_000)
    .sort((a, b) => a.time - b.time);
  if (filtered.length === 0) return [];

  const points: TrendPoint[] = [];
  for (let i = 0; i < filtered.length; i++) {
    const cur = filtered[i];
    if (i > 0 && cur.time - filtered[i - 1].time > GAP_BREAK_MS) {
      points.push({ time: Math.round((filtered[i - 1].time + cur.time) / 2), value: null });
    }
    points.push({ time: cur.time, value: Math.round(clampPercent(cur.value) * 10) / 10 });
  }
  return points;
}

function pickPrimaryLimit(limits: UsageLimit[], now: Date): UsageLimit | null {
  if (limits.length === 0) return null;
  const live = limits.filter((l) => !l.resetsAt || l.resetsAt.getTime() > now.getTime());
  const pool = live.length > 0 ? live : limits;
  return pool.reduce((best, cur) => (cur.usedPercent > best.usedPercent ? cur : best), pool[0]);
}

interface AccState {
  provider: ProviderId;
  rawKey: string;
  latestAt: Date;
  plan: string | null;
  limits: UsageLimit[];
  credits: CreditBalance[];
  resetCount: number | null;
  resets: ManualResetVoucher[];
  weekPeaks: Map<string, number>;
  series7d: { time: number; value: number }[];
}

class HistoryAccumulator {
  private readonly now: Date;
  private readonly eightWeeksAgoMs: number;
  private readonly sevenDaysAgoMs: number;
  private readonly accMap = new Map<string, AccState>();
  private readonly ampTotals = new Map<string, { spend: number; orb: number }>();

  constructor(now: Date) {
    this.now = now;
    this.eightWeeksAgoMs = now.getTime() - 56 * 24 * 3600 * 1000;
    this.sevenDaysAgoMs = now.getTime() - 7 * 24 * 3600 * 1000;
  }

  ingestSample(s: Record<string, unknown> | null): void {
    if (!s || typeof s !== "object") return;
    const provider: ProviderId | null = isProviderId(s.provider)
      ? s.provider
      : isProviderId(s.id)
        ? s.id
        : null;
    if (!provider) return;
    const hasNestedSnapshot = Boolean(s.snapshot && typeof s.snapshot === "object");
    const snap = (hasNestedSnapshot ? s.snapshot : s) as Record<string, unknown>;
    const fetchedAt = parsePulsarDate(snap.fetchedAt);
    if (!fetchedAt) return;

    const rawKey = canonicalAccountKey(provider, hasNestedSnapshot ? s.accountID : s.accountID ?? s.id);
    const mapKey = `${provider}::${rawKey}`;
    const limits = parseWindows(snap.windows, provider);

    let acc = this.accMap.get(mapKey);
    if (!acc) {
      if (this.accMap.size >= MAX_ACCOUNTS) return;
      acc = {
        provider,
        rawKey,
        latestAt: new Date(0),
        plan: null,
        limits: [],
        credits: [],
        resetCount: null,
        resets: [],
        weekPeaks: new Map(),
        series7d: [],
      };
      this.accMap.set(mapKey, acc);
    }

    const primaryCandidates =
      provider === "gemini" && limits.some((l) => !l.isPartnerBucket)
        ? limits.filter((l) => !l.isPartnerBucket)
        : limits;
    if (primaryCandidates.length > 0) {
      const peak = primaryCandidates.reduce((m, l) => Math.max(m, l.usedPercent), 0);
      if (fetchedAt.getTime() >= this.eightWeeksAgoMs) {
        const wk = mondayKey(fetchedAt);
        acc.weekPeaks.set(wk, Math.max(acc.weekPeaks.get(wk) ?? 0, peak));
      }
      if (fetchedAt.getTime() >= this.sevenDaysAgoMs && acc.series7d.length < MAX_TREND_POINTS) {
        acc.series7d.push({ time: fetchedAt.getTime(), value: peak });
      }
    }

    if (fetchedAt.getTime() >= acc.latestAt.getTime()) {
      acc.latestAt = fetchedAt;
      acc.plan = cleanText(snap.plan) || acc.plan;
      acc.limits = limits;
      acc.credits = parseCredits(snap.credits);
      const { resetCount, resets } = parseResets(snap.manualResets, snap.resets);
      acc.resetCount = resetCount ?? (typeof snap.resetCount === "number" ? snap.resetCount : null);
      acc.resets = resets;
    }
  }

  ingestAmpReport(r: Record<string, unknown> | null): void {
    if (!r || typeof r !== "object") return;
    const start = parsePulsarDate(r.start);
    if (!start || start.getTime() < this.eightWeeksAgoMs) return;
    const rawKey = canonicalAccountKey("amp", r.accountID ?? r.id);
    const mapKey = `amp::${rawKey}`;
    const prev = this.ampTotals.get(mapKey) ?? { spend: 0, orb: 0 };
    const cost = typeof r.recordedCostUSD === "number" ? r.recordedCostUSD : typeof r.cost === "number" ? r.cost : 0;
    const orb =
      typeof r.includedOrbHours === "number"
        ? r.includedOrbHours
        : typeof r.orbHours === "number"
          ? r.orbHours
          : 0;
    if (Number.isFinite(cost) && cost >= 0) prev.spend += cost;
    if (Number.isFinite(orb) && orb >= 0) prev.orb += orb;
    this.ampTotals.set(mapKey, prev);
  }

  finalize(widgetSnapshotJson: string | null): DashboardData {
    const sortedEntries = Array.from(this.accMap.entries()).sort(([, a], [, b]) => {
      const pa = PROVIDER_ORDER.indexOf(a.provider);
      const pb = PROVIDER_ORDER.indexOf(b.provider);
      if (pa !== pb) return pa - pb;
      return a.rawKey.localeCompare(b.rawKey);
    });

    const providerCounts = new Map<ProviderId, number>();
    const accounts: ProviderAccount[] = [];
    for (const [mapKey, acc] of sortedEntries) {
      const idx = (providerCounts.get(acc.provider) ?? 0) + 1;
      providerCounts.set(acc.provider, idx);
      const meta = PROVIDER_META[acc.provider];
      const title = idx <= 1 ? meta.name : `${meta.name} · ${idx}`;
      const shortTitle = idx <= 1 ? meta.shortName : `${meta.shortName} ${idx}`;
      const weekValues = Array.from(acc.weekPeaks.values());
      const weeklyPeak8w = weekValues.length > 0 ? Math.max(...weekValues) : null;
      const weeklyAvg8w =
        weekValues.length > 0 ? weekValues.reduce((s, v) => s + v, 0) / weekValues.length : null;
      const ampSum = acc.provider === "amp" ? this.ampTotals.get(mapKey) : undefined;

      accounts.push({
        stableId: `${acc.provider}-${idx}`,
        provider: acc.provider,
        accountIndex: idx,
        title,
        shortTitle,
        plan: acc.plan,
        fetchedAt: acc.latestAt,
        limits: acc.limits,
        credits: acc.credits,
        resetCount: acc.resetCount,
        resets: acc.resets,
        weeklyPeak8w,
        weeklyAvg8w,
        recordedWeeks8w: weekValues.length,
        ampSpend8w: ampSum && ampSum.spend > 0 ? ampSum.spend : null,
        ampOrbHours8w: ampSum && ampSum.orb > 0 ? ampSum.orb : null,
        trendPoints: buildTrendSeries(acc.series7d, 7 * 24 * 3600 * 1000, this.now.getTime()),
      });
    }

    const parsedWidget = parseWidgetSnapshot(widgetSnapshotJson, this.now);
    const historyGauges = buildGaugesFromAccounts(accounts, this.now);
    const newestHistoryAt = accounts.reduce<Date | null>(
      (latest, a) => (!latest || a.fetchedAt > latest ? a.fetchedAt : latest),
      null,
    );
    const useWidgetGauges =
      parsedWidget !== null &&
      parsedWidget.updatedAt !== null &&
      (!newestHistoryAt || parsedWidget.updatedAt.getTime() >= newestHistoryAt.getTime() - 10 * 60 * 1000);
    const gauges: GaugeSummary[] = useWidgetGauges && parsedWidget ? parsedWidget.gauges : historyGauges;

    const headroom: HeadroomCandidate[] = gauges
      .filter((g) => !g.isStale || gauges.every((x) => x.isStale))
      .map((g) => ({
        id: g.id,
        provider: g.provider,
        label: g.title,
        bucketLabel: g.bucketLabel,
        usedPercent: g.usedPercent,
        remainingPercent: g.remainingPercent,
        resetsAt: g.resetsAt,
      }))
      .sort((a, b) => {
        if (Math.abs(b.remainingPercent - a.remainingPercent) > 0.5) {
          return b.remainingPercent - a.remainingPercent;
        }
        const at = a.resetsAt?.getTime() ?? Number.MAX_SAFE_INTEGER;
        const bt = b.resetsAt?.getTime() ?? Number.MAX_SAFE_INTEGER;
        return at - bt;
      });

    const upcoming: UpcomingEvent[] = [];
    const seenUpcoming = new Set<string>();
    if (parsedWidget && parsedWidget.upcoming.length > 0) {
      for (const ev of parsedWidget.upcoming) {
        if (!seenUpcoming.has(ev.id)) {
          seenUpcoming.add(ev.id);
          upcoming.push(ev);
        }
      }
    }
    for (const g of gauges) {
      if (g.resetsAt && g.resetsAt.getTime() > this.now.getTime()) {
        const key = `reset::${g.id}::${Math.round(g.resetsAt.getTime() / 60_000)}`;
        if (!seenUpcoming.has(key)) {
          seenUpcoming.add(key);
          upcoming.push({
            id: key,
            kind: "quota-reset",
            provider: g.provider,
            title: g.title,
            detail: `${g.bucketLabel} resets (${Math.round(g.usedPercent)}% used)`,
            date: g.resetsAt,
            urgent: g.usedPercent >= 90,
          });
        }
      }
    }
    for (const acc of accounts) {
      for (const l of acc.limits) {
        if (!l.resetsAt || l.resetsAt.getTime() <= this.now.getTime()) continue;
        const key = `limit::${acc.stableId}::${l.shortName}::${Math.round(l.resetsAt.getTime() / 60_000)}`;
        if (seenUpcoming.has(key)) continue;
        const duplicateGauge = upcoming.some(
          (u) =>
            u.provider === acc.provider &&
            u.kind === "quota-reset" &&
            Math.abs(u.date.getTime() - l.resetsAt!.getTime()) < 120_000,
        );
        if (duplicateGauge) continue;
        seenUpcoming.add(key);
        upcoming.push({
          id: key,
          kind: "quota-reset",
          provider: acc.provider,
          title: acc.title,
          detail: `${l.shortName} resets (${Math.round(l.usedPercent)}% used)`,
          date: l.resetsAt,
          urgent: l.usedPercent >= 90,
        });
      }
      for (const v of acc.resets) {
        if (!v.expiresAt || v.expiresAt.getTime() <= this.now.getTime()) continue;
        const hoursLeft = (v.expiresAt.getTime() - this.now.getTime()) / 3_600_000;
        const key = `voucher::${acc.stableId}::${v.name}::${Math.round(v.expiresAt.getTime() / 60_000)}`;
        if (seenUpcoming.has(key)) continue;
        seenUpcoming.add(key);
        upcoming.push({
          id: key,
          kind: "voucher-expiry",
          provider: acc.provider,
          title: acc.title,
          detail: `${v.name} expires`,
          date: v.expiresAt,
          urgent: hoursLeft <= 48,
        });
      }
    }
    upcoming.sort((a, b) => a.date.getTime() - b.date.getTime());

    const updatedAt =
      useWidgetGauges && parsedWidget?.updatedAt && (!newestHistoryAt || parsedWidget.updatedAt > newestHistoryAt)
        ? parsedWidget.updatedAt
        : newestHistoryAt;

    return {
      accounts,
      gauges,
      headroom,
      upcoming,
      sourcePath: null,
      updatedAt,
      error: null,
    };
  }
}

function parseWidgetSnapshot(
  widgetSnapshotJson: string | null,
  now: Date,
): { gauges: GaugeSummary[]; upcoming: UpcomingEvent[]; updatedAt: Date | null } | null {
  if (!widgetSnapshotJson) return null;
  try {
    const ws = JSON.parse(widgetSnapshotJson) as RawWidgetSnapshot;
    const updatedAt = parsePulsarDate(ws.updatedAt);
    if (!Array.isArray(ws.rows) || ws.rows.length === 0) return null;
    const fetched = updatedAt ?? now;
    const stale = (now.getTime() - fetched.getTime()) / 60_000 >= STALE_MINUTES;
    const gauges: GaugeSummary[] = [];
    for (let i = 0; i < ws.rows.length; i++) {
      const r = ws.rows[i];
      if (!isProviderId(r.provider) || typeof r.usedPercent !== "number") continue;
      const used = clampPercent(r.usedPercent);
      const title = cleanText(r.title) || PROVIDER_META[r.provider].name;
      const isPartner = r.provider === "gemini" && !title.toLowerCase().includes("gemini");
      const shortTitle = isPartner
        ? "AGY 3P"
        : title === "ChatGPT / Codex"
          ? "Codex"
          : title === "AMP Code"
            ? "AMP"
            : title.slice(0, 12);
      gauges.push({
        id: cleanText(r.id) || `widget-${r.provider}-${i}`,
        provider: r.provider,
        title,
        shortTitle,
        bucketLabel: cleanText(r.bucketLabel) || "Quota",
        usedPercent: used,
        remainingPercent: clampPercent(100 - used),
        resetsAt: parsePulsarDate(r.resetsAt),
        fetchedAt: fetched,
        isStale: stale,
        paceNote: null,
        isPartnerBucket: isPartner,
      });
    }
    const upcoming: UpcomingEvent[] = [];
    if (Array.isArray(ws.upcomingEvents)) {
      for (let i = 0; i < ws.upcomingEvents.length; i++) {
        const raw = ws.upcomingEvents[i];
        if (!raw || !isProviderId(raw.provider)) continue;
        const dt = parsePulsarDate(raw.date);
        if (!dt || dt.getTime() <= now.getTime()) continue;
        const isVoucher = raw.kind === "manualResetExpiry" || raw.kind === "voucher-expiry";
        const hoursLeft = (dt.getTime() - now.getTime()) / 3_600_000;
        upcoming.push({
          id: cleanText(raw.id) || `snap-ev-${raw.provider}-${i}`,
          kind: isVoucher ? "voucher-expiry" : "quota-reset",
          provider: raw.provider,
          title: cleanText(raw.title) || PROVIDER_META[raw.provider].name,
          detail: cleanText(raw.detail) || "Upcoming reset",
          date: dt,
          urgent: isVoucher ? hoursLeft <= 48 : hoursLeft <= 6,
        });
      }
    }
    return gauges.length > 0 ? { gauges, upcoming, updatedAt } : null;
  } catch {
    return null;
  }
}

/**
 * O(1)-RAM streaming parser for PULSARBAR's top-level `samples` and `ampReports` arrays.
 * Reads 64 KB chunks from disk and JSON.parses one element at a time so multi-MB archives
 * stay far below Raycast's 100 MB V8 worker heap limit.
 */
async function streamHistoryFile(fh: fs.FileHandle, acc: HistoryAccumulator): Promise<boolean> {
  const chunkBuf = Buffer.allocUnsafe(STREAM_CHUNK_BYTES);
  let offset = 0;

  let inString = false;
  let escape = false;
  let rootDepth = 0;
  let currentKey = "";
  let capturingKey = false;
  let keyBuf = "";
  let awaitingColon = false;
  let awaitingValue = false;
  let activeArray: "samples" | "ampReports" | null = null;
  let activeArrayDepth = 0; // nested bracket depth inside activeArray

  let elemDepth = 0;
  let elemChunks: string[] = [];
  let elemBytes = 0;
  let elemOversized = false;
  let sawValidRoot = false;

  const flushElement = () => {
    if (!elemOversized && elemChunks.length > 0) {
      const raw = elemChunks.join("");
      try {
        const obj = JSON.parse(raw) as Record<string, unknown>;
        if (activeArray === "samples") acc.ingestSample(obj);
        else if (activeArray === "ampReports") acc.ingestAmpReport(obj);
      } catch {
        // Skip malformed individual record.
      }
    }
    elemChunks = [];
    elemBytes = 0;
    elemOversized = false;
  };

  const decoder = new StringDecoder("utf8");
  for (;;) {
    const { bytesRead } = await fh.read(chunkBuf, 0, STREAM_CHUNK_BYTES, offset);
    if (bytesRead === 0) {
      const tail = decoder.end();
      if (tail.length === 0) break;
      // Process any final flushed UTF-8 scalar cleanly.
      if (elemDepth > 0 && !elemOversized) {
        elemBytes += tail.length;
        if (elemBytes <= MAX_SINGLE_RECORD_BYTES) elemChunks.push(tail);
      }
      break;
    }
    offset += bytesRead;
    const text = decoder.write(chunkBuf.subarray(0, bytesRead));

    let elemStart = elemDepth > 0 ? 0 : -1;

    for (let i = 0; i < text.length; i++) {
      const ch = text[i];

      if (inString) {
        if (escape) {
          escape = false;
        } else if (ch === "\\") {
          escape = true;
        } else if (ch === '"') {
          inString = false;
          if (capturingKey) {
            capturingKey = false;
            currentKey = keyBuf;
            keyBuf = "";
            awaitingColon = true;
          }
        } else if (capturingKey && keyBuf.length < 32) {
          keyBuf += ch;
        }
        continue;
      }

      if (ch === '"') {
        inString = true;
        if (rootDepth === 1 && activeArray === null && !awaitingColon && !awaitingValue) {
          capturingKey = true;
          keyBuf = "";
        }
        continue;
      }

      // Inside an active element object of `samples` or `ampReports`
      if (elemDepth > 0) {
        if (ch === "{") {
          elemDepth += 1;
        } else if (ch === "}") {
          elemDepth -= 1;
          if (elemDepth === 0) {
            if (!elemOversized && elemStart >= 0) {
              const slice = text.slice(elemStart, i + 1);
              elemBytes += slice.length;
              if (elemBytes > MAX_SINGLE_RECORD_BYTES) {
                elemOversized = true;
              } else {
                elemChunks.push(slice);
              }
            }
            elemStart = -1;
            flushElement();
          }
        }
        continue;
      }

      // Inside `samples` or `ampReports` array between elements
      if (activeArray !== null) {
        if (ch === "{") {
          elemDepth = 1;
          elemStart = i;
          elemChunks = [];
          elemBytes = 0;
          elemOversized = false;
        } else if (ch === "[") {
          activeArrayDepth += 1;
        } else if (ch === "]") {
          activeArrayDepth -= 1;
          if (activeArrayDepth === 0) {
            activeArray = null;
          }
        }
        continue;
      }

      // Root object navigation
      if (ch === "{") {
        rootDepth += 1;
        if (rootDepth === 1) sawValidRoot = true;
        awaitingValue = false;
      } else if (ch === "}") {
        rootDepth = Math.max(0, rootDepth - 1);
        awaitingColon = false;
        awaitingValue = false;
      } else if (rootDepth === 1) {
        if (awaitingColon) {
          if (ch === ":") {
            awaitingColon = false;
            awaitingValue = true;
          }
        } else if (awaitingValue) {
          if (ch === " " || ch === "\t" || ch === "\r" || ch === "\n") {
            continue;
          }
          if (ch === "[" && (currentKey === "samples" || currentKey === "ampReports")) {
            activeArray = currentKey;
            activeArrayDepth = 1;
            awaitingValue = false;
          } else if (ch === ",") {
            awaitingValue = false;
            currentKey = "";
          } else if (ch === "[" || ch === "{") {
            // Skip other root containers via rootDepth tracking
            rootDepth += 1;
            awaitingValue = false;
          }
        } else if (ch === ",") {
          currentKey = "";
        }
      } else if (ch === "[") {
        rootDepth += 1;
      } else if (ch === "]") {
        rootDepth = Math.max(0, rootDepth - 1);
      }
    }

    if (elemDepth > 0 && elemStart >= 0 && !elemOversized) {
      const tail = text.slice(elemStart);
      elemBytes += tail.length;
      if (elemBytes > MAX_SINGLE_RECORD_BYTES) {
        elemOversized = true;
        elemChunks = [];
      } else {
        elemChunks.push(tail);
      }
    }
  }

  return sawValidRoot;
}

export function decodeHistoryArchive(
  rawJson: string,
  widgetSnapshotJson: string | null = null,
  now = new Date(),
): DashboardData {
  let parsed: Record<string, unknown>;
  try {
    parsed = JSON.parse(rawJson) as Record<string, unknown>;
  } catch {
    return emptyDashboard("Could not parse local usage-history.json.");
  }

  const acc = new HistoryAccumulator(now);
  const samples = Array.isArray(parsed.samples) ? parsed.samples : [];
  for (const s of samples) acc.ingestSample(s as Record<string, unknown> | null);
  const ampReports = Array.isArray(parsed.ampReports) ? parsed.ampReports : [];
  for (const r of ampReports) acc.ingestAmpReport(r as Record<string, unknown> | null);

  return acc.finalize(widgetSnapshotJson);
}

function buildGaugesFromAccounts(accounts: ProviderAccount[], now: Date): GaugeSummary[] {
  const gauges: GaugeSummary[] = [];
  for (const acc of accounts) {
    const stale = (now.getTime() - acc.fetchedAt.getTime()) / 60_000 >= STALE_MINUTES;
    if (acc.provider === "gemini") {
      const geminiOnly = acc.limits.filter((l) => !l.isPartnerBucket);
      const partnerOnly = acc.limits.filter((l) => l.isPartnerBucket);
      const gBest = pickPrimaryLimit(geminiOnly, now);
      if (gBest) {
        gauges.push({
          id: `${acc.stableId}-gemini`,
          provider: "gemini",
          title: acc.accountIndex <= 1 ? "Gemini" : `Gemini · ${acc.accountIndex}`,
          shortTitle: acc.accountIndex <= 1 ? "Gemini" : `Gemini ${acc.accountIndex}`,
          bucketLabel: gBest.shortName,
          usedPercent: gBest.usedPercent,
          remainingPercent: gBest.remainingPercent,
          resetsAt: gBest.resetsAt,
          fetchedAt: acc.fetchedAt,
          isStale: stale,
          paceNote: paceNoteForLimit(gBest, now),
          isPartnerBucket: false,
        });
      }
      const pBest = pickPrimaryLimit(partnerOnly, now);
      if (pBest) {
        gauges.push({
          id: `${acc.stableId}-partner`,
          provider: "gemini",
          title: acc.accountIndex <= 1 ? "AGY · Claude/GPT" : `AGY 3P · ${acc.accountIndex}`,
          shortTitle: acc.accountIndex <= 1 ? "AGY 3P" : `AGY 3P ${acc.accountIndex}`,
          bucketLabel: pBest.shortName,
          usedPercent: pBest.usedPercent,
          remainingPercent: pBest.remainingPercent,
          resetsAt: pBest.resetsAt,
          fetchedAt: acc.fetchedAt,
          isStale: stale,
          paceNote: paceNoteForLimit(pBest, now),
          isPartnerBucket: true,
        });
      }
      if (gBest || pBest) continue;
    }

    const best = pickPrimaryLimit(acc.limits, now);
    if (!best) continue;
    gauges.push({
      id: acc.stableId,
      provider: acc.provider,
      title: acc.title,
      shortTitle: acc.shortTitle,
      bucketLabel: best.shortName,
      usedPercent: best.usedPercent,
      remainingPercent: best.remainingPercent,
      resetsAt: best.resetsAt,
      fetchedAt: acc.fetchedAt,
      isStale: stale,
      paceNote: paceNoteForLimit(best, now),
    });
  }
  return gauges;
}

function emptyDashboard(error: string): DashboardData {
  return {
    accounts: [],
    gauges: [],
    headroom: [],
    upcoming: [],
    sourcePath: null,
    updatedAt: null,
    error,
  };
}

/**
 * Ultra-fast loader for the Gauges widget: reads the ~1 KB macOS `widget-snapshot.json`
 * directly without touching the multi-MB `usage-history.json`, falling back to streaming
 * history only when no snapshot is available or a custom path is configured.
 */
export async function loadGaugesFast(customHistoryPath?: string, now = new Date()): Promise<DashboardData> {
  if (!customHistoryPath?.trim()) {
    const snap = await readFirstWidgetSnapshot();
    if (snap) {
      const parsed = parseWidgetSnapshot(snap.raw, now);
      if (parsed && parsed.gauges.length > 0) {
        const acc = new HistoryAccumulator(now);
        const data = acc.finalize(snap.raw);
        data.sourcePath = snap.path;
        return data;
      }
    }
  }
  return loadDashboardData(customHistoryPath, now);
}

export async function loadUpcomingFast(customHistoryPath?: string, now = new Date()): Promise<DashboardData> {
  if (!customHistoryPath?.trim()) {
    const snap = await readFirstWidgetSnapshot();
    if (snap) {
      const parsed = parseWidgetSnapshot(snap.raw, now);
      if (parsed && (parsed.upcoming.length > 0 || parsed.gauges.some((g) => g.resetsAt && g.resetsAt > now))) {
        const acc = new HistoryAccumulator(now);
        const data = acc.finalize(snap.raw);
        data.sourcePath = snap.path;
        return data;
      }
    }
  }
  return loadDashboardData(customHistoryPath, now);
}

export async function loadDashboardData(customHistoryPath?: string, now = new Date()): Promise<DashboardData> {
  const candidates = customHistoryPath?.trim() ? [customHistoryPath.trim()] : defaultHistoryCandidates();

  let openedHistory: { fh: fs.FileHandle; size: number; path: string } | null = null;
  for (const candidate of candidates) {
    const opened = await openRegularFileBounded(candidate, MAX_HISTORY_BYTES);
    if (opened) {
      openedHistory = { ...opened, path: candidate };
      break;
    }
  }

  const snap = customHistoryPath?.trim() ? null : await readFirstWidgetSnapshot();
  const widgetRaw = snap?.raw ?? null;
  const snapshotPath = snap?.path ?? null;

  if (!openedHistory && widgetRaw === null) {
    return emptyDashboard("Open PULSARBAR once to record local AI usage data.");
  }

  const acc = new HistoryAccumulator(now);
  if (openedHistory) {
    try {
      const valid = await streamHistoryFile(openedHistory.fh, acc);
      if (!valid && widgetRaw === null) {
        return emptyDashboard("Could not parse local usage-history.json.");
      }
    } finally {
      await openedHistory.fh.close().catch(() => undefined);
    }
  }

  const data = acc.finalize(widgetRaw);
  data.sourcePath = openedHistory?.path ?? snapshotPath;
  return data;
}
