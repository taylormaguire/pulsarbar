import type {
  DashboardData,
  LocalAgentSummary,
  ProviderId,
  UpcomingEvent,
  UsageLimit,
} from "./types";

export interface ProviderMeta {
  id: ProviderId;
  name: string;
  shortName: string;
  color: string;
  icon: string;
  usageUrl: string;
}

export const PROVIDER_META: Record<ProviderId, ProviderMeta> = {
  claude: {
    id: "claude",
    name: "Claude",
    shortName: "Claude",
    color: "#D97757",
    icon: "claude.png",
    usageUrl: "https://claude.ai/settings/usage",
  },
  codex: {
    id: "codex",
    name: "ChatGPT / Codex",
    shortName: "Codex",
    color: "#10A37F",
    icon: "codex.png",
    usageUrl: "https://chatgpt.com/codex/settings/usage",
  },
  gemini: {
    id: "gemini",
    name: "Gemini / Antigravity",
    shortName: "Gemini",
    color: "#4F8EF7",
    icon: "gemini.png",
    usageUrl: "https://aistudio.google.com/",
  },
  grok: {
    id: "grok",
    name: "Grok",
    shortName: "Grok",
    color: "#B4C0D4",
    icon: "grok.svg",
    usageUrl: "https://grok.com/dashboard/usage",
  },
  amp: {
    id: "amp",
    name: "AMP Code",
    shortName: "AMP",
    color: "#A78BFA",
    icon: "amp.png",
    usageUrl: "https://ampcode.com/settings",
  },
};

export const PROVIDER_ORDER: ProviderId[] = ["claude", "codex", "gemini", "grok", "amp"];

export function cleanText(input: unknown, maxLen = 120): string {
  if (typeof input !== "string") return "";
  // Strip ASCII controls, C1 controls, and Unicode bidirectional override characters.
  let out = "";
  for (const ch of input) {
    const cp = ch.codePointAt(0) ?? 0;
    if (
      cp < 0x20 ||
      (cp >= 0x7f && cp <= 0x9f) ||
      cp === 0x061c ||
      (cp >= 0x200b && cp <= 0x200f) ||
      (cp >= 0x2028 && cp <= 0x202e) ||
      (cp >= 0x2066 && cp <= 0x2069) ||
      cp === 0xfeff
    ) {
      continue;
    }
    out += ch;
    if (out.length >= maxLen) break;
  }
  return out.trim();
}

export function clampPercent(value: number): number {
  if (!Number.isFinite(value)) return 0;
  return Math.max(0, Math.min(100, value));
}

export function shortBucketLabel(title: string): string {
  const lower = title.toLowerCase();
  if (lower.includes("5-hour") || lower.includes("5h") || lower.includes("session")) return "5h";
  if (lower.includes("weekly") || lower.includes("7-day")) return "Weekly";
  if (lower.includes("daily") || lower.includes("24h")) return "Daily";
  if (lower.includes("monthly")) return "Monthly";
  if (lower.includes("fable")) return "Fable";
  if (lower.includes("sonnet")) return "Sonnet";
  if (lower.includes("opus")) return "Opus";
  const tail = title.split(" · ").pop() ?? title;
  return tail.slice(0, 12);
}

export function formatPercent(usedPercent: number, showRemaining: boolean): string {
  const value = showRemaining ? 100 - clampPercent(usedPercent) : clampPercent(usedPercent);
  return `${Math.round(value)}%`;
}

export function formatTokens(count: number): string {
  if (!Number.isFinite(count) || count <= 0) return "0";
  if (count >= 1_000_000_000) return `${(count / 1_000_000_000).toFixed(2)}B`;
  if (count >= 1_000_000) return `${(count / 1_000_000).toFixed(1)}M`;
  if (count >= 1_000) return `${(count / 1_000).toFixed(1)}K`;
  return `${Math.round(count)}`;
}

export function formatUsd(amount: number): string {
  if (!Number.isFinite(amount) || amount < 0) return "$0.00";
  if (amount >= 1000) {
    return `$${Math.round(amount).toLocaleString("en-US")}`;
  }
  return `$${amount.toFixed(2)}`;
}

export function formatCountdown(target: Date | null, now = new Date()): string {
  if (!target) return "";
  const diffSec = Math.round((target.getTime() - now.getTime()) / 1000);
  if (diffSec <= 0) return "now";
  if (diffSec < 60) return "<1m";
  const totalMin = Math.floor(diffSec / 60);
  if (totalMin < 60) return `${totalMin}m`;
  const totalHours = Math.floor(totalMin / 60);
  const remMin = totalMin % 60;
  if (totalHours < 24) {
    return remMin > 0 ? `${totalHours}h ${remMin}m` : `${totalHours}h`;
  }
  const days = Math.floor(totalHours / 24);
  const remHours = totalHours % 24;
  return remHours > 0 ? `${days}d ${remHours}h` : `${days}d`;
}

export function formatAge(at: Date, now = new Date()): string {
  const diffSec = Math.max(0, Math.round((now.getTime() - at.getTime()) / 1000));
  if (diffSec < 60) return "just now";
  const mins = Math.floor(diffSec / 60);
  if (mins < 60) return `${mins}m ago`;
  const hours = Math.floor(mins / 60);
  if (hours < 24) return `${hours}h ago`;
  return `${Math.floor(hours / 24)}d ago`;
}

export function paceNoteForLimit(limit: UsageLimit, now = new Date()): string | null {
  if (limit.usedPercent >= 100) return "Limit reached";
  if (!limit.resetsAt || !limit.windowMs || limit.windowMs <= 0) return null;
  const remainingMs = limit.resetsAt.getTime() - now.getTime();
  if (remainingMs <= 0 || remainingMs >= limit.windowMs) return null;
  const expected = 100 * (1 - remainingMs / limit.windowMs);
  const delta = Math.round(limit.usedPercent - expected);
  if (delta >= 10 && limit.usedPercent > 0) {
    return `${delta} pts ahead of pace`;
  }
  if (delta <= -15 && expected >= 20) {
    return `${-delta} pts behind pace`;
  }
  return null;
}

export function gaugeColor(provider: ProviderId, usedPercent: number, mode: "pressure" | "provider"): string {
  if (mode === "pressure") {
    if (usedPercent >= 95) return "#EF4444";
    if (usedPercent >= 80) return "#F59E0B";
  }
  return PROVIDER_META[provider].color;
}

function mdEscape(s: string): string {
  return cleanText(s, 120).replace(/\|/g, "·");
}

export function buildWeeklyMarkdownDigest(
  dashboard: DashboardData,
  agents: LocalAgentSummary | null,
  now = new Date(),
): string {
  const dateLabel = now.toLocaleDateString("en-US", {
    month: "short",
    day: "numeric",
    year: "numeric",
  });
  const lines: string[] = [
    `# PULSARBAR Weekly Digest (${dateLabel})`,
    "",
    `- **Connected accounts**: ${dashboard.accounts.length}`,
  ];
  if (dashboard.headroom.length > 0) {
    const top = dashboard.headroom[0];
    lines.push(
      `- **Most headroom right now**: ${mdEscape(top.label)} (${Math.round(top.remainingPercent)}% left · ${mdEscape(top.bucketLabel)})`,
    );
  }
  lines.push("");

  if (dashboard.accounts.length > 0) {
    lines.push("## Provider Pressure (8W)");
    lines.push("| Provider | Current | 8W Peak | 8W Avg | AMP Spend |");
    lines.push("| :--- | ---: | ---: | ---: | ---: |");
    for (const acc of dashboard.accounts) {
      const current = acc.limits.reduce((max, l) => Math.max(max, l.usedPercent), 0);
      const peak = acc.weeklyPeak8w != null ? `${Math.round(acc.weeklyPeak8w)}%` : "—";
      const avg = acc.weeklyAvg8w != null ? `${Math.round(acc.weeklyAvg8w)}%` : "—";
      const spend = acc.ampSpend8w != null ? formatUsd(acc.ampSpend8w) : "—";
      lines.push(`| ${mdEscape(acc.title)} | ${Math.round(current)}% | ${peak} | ${avg} | ${spend} |`);
    }
    lines.push("");
  }

  if (agents && agents.hasActivity) {
    const w = agents.combined7d;
    lines.push("## Local Coding Agents (7d)");
    lines.push(
      `- **Combined**: ${w.sessions} sessions · ${formatTokens(w.totalTokens)} tokens · ${Math.round(w.cacheHitPercent)}% cache · ~${formatUsd(w.estimatedUsd)} API equiv.`,
    );
    lines.push("");
  }

  if (dashboard.upcoming.length > 0) {
    lines.push("## Upcoming Resets");
    for (const ev of dashboard.upcoming.slice(0, 5)) {
      lines.push(`- **${mdEscape(ev.title)}**: ${mdEscape(ev.detail)} (in ${formatCountdown(ev.date, now)})`);
    }
  }

  return lines.join("\n").trim() + "\n";
}

function icsUtc(date: Date): string {
  const pad = (n: number) => String(n).padStart(2, "0");
  return (
    `${date.getUTCFullYear()}${pad(date.getUTCMonth() + 1)}${pad(date.getUTCDate())}` +
    `T${pad(date.getUTCHours())}${pad(date.getUTCMinutes())}${pad(date.getUTCSeconds())}Z`
  );
}

function icsEscape(s: string): string {
  return s
    .replace(/\r/g, "")
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "")
    .replace(/\\/g, "\\\\")
    .replace(/\n/g, "\\n")
    .replace(/;/g, "\\;")
    .replace(/,/g, "\\,");
}

function safeIcsUid(raw: string, index: number): string {
  const clean = raw.replace(/[^a-zA-Z0-9_-]/g, "").slice(0, 64);
  return clean.length > 0 ? clean : `event-${index}`;
}

export function buildUpcomingICS(events: UpcomingEvent[], now = new Date()): string {
  const stamp = icsUtc(now);
  const lines = [
    "BEGIN:VCALENDAR",
    "VERSION:2.0",
    "PRODID:-//PULSARBAR//Raycast Extension//EN",
    "CALSCALE:GREGORIAN",
    "METHOD:PUBLISH",
  ];
  for (let i = 0; i < events.length; i++) {
    const ev = events[i];
    const start = icsUtc(ev.date);
    const end = icsUtc(new Date(ev.date.getTime() + 15 * 60 * 1000));
    lines.push(
      "BEGIN:VEVENT",
      `UID:${safeIcsUid(ev.id, i)}@pulsarbar.local`,
      `DTSTAMP:${stamp}`,
      `DTSTART:${start}`,
      `DTEND:${end}`,
      `SUMMARY:${icsEscape(`PULSARBAR: ${ev.title} — ${ev.detail}`)}`,
    );
    if (ev.kind === "voucher-expiry") {
      lines.push(
        "BEGIN:VALARM",
        "ACTION:DISPLAY",
        "TRIGGER:-PT24H",
        `DESCRIPTION:${icsEscape(`${ev.title} ${ev.detail}`)}`,
        "END:VALARM",
      );
    }
    lines.push("END:VEVENT");
  }
  lines.push("END:VCALENDAR");
  return lines.join("\r\n") + "\r\n";
}
