'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const MAX_SNAPSHOT_BYTES = 256 * 1024;
const APPLE_EPOCH_OFFSET_MS = 978307200 * 1000;
const SHORT_CODES = {
  claude: 'CLD',
  codex: 'CDX',
  gemini: 'GEM',
  grok: 'GRK',
  amp: 'AMP',
};

function sanitizeInline(raw, maxLen = 64) {
  if (typeof raw !== 'string') return '';
  let out = '';
  for (let i = 0; i < raw.length && out.length < maxLen; i++) {
    const code = raw.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) continue;
    const ch = raw[i];
    // Escape characters that could alter Markdown table/link rendering in hover tooltips.
    if (ch === '|' || ch === '`' || ch === '[' || ch === ']' || ch === '(' || ch === ')') {
      out += ' ';
    } else {
      out += ch;
    }
  }
  return out.replace(/\s+/g, ' ').trim();
}

function parseTimestampMs(raw) {
  if (typeof raw === 'number' && Number.isFinite(raw)) {
    if (raw > 1e12) return raw;
    if (raw > 1e9) return raw * 1000;
    if (raw > 0) return APPLE_EPOCH_OFFSET_MS + raw * 1000;
    return null;
  }
  if (typeof raw === 'string' && raw.trim()) {
    const parsed = Date.parse(raw);
    return Number.isFinite(parsed) ? parsed : null;
  }
  return null;
}

function defaultSnapshotCandidates(platform = process.platform, home = os.homedir(), env = process.env) {
  const dirs = [];
  if (platform === 'darwin') {
    dirs.push(path.join(home, 'Library', 'Application Support', 'AI Bar'));
    dirs.push(path.join(home, 'Library', 'Application Support', 'PULSARBAR'));
    dirs.push(path.join(home, 'Library', 'Application Support', 'com.pulsarbar.desktop'));
  } else if (platform === 'win32') {
    const appData = env.APPDATA || path.join(home, 'AppData', 'Roaming');
    dirs.push(path.join(appData, 'PULSARBAR'));
    dirs.push(path.join(appData, 'com.pulsarbar.desktop'));
    dirs.push(path.join(appData, 'AI Bar'));
  } else {
    const xdg = env.XDG_DATA_HOME || path.join(home, '.local', 'share');
    dirs.push(path.join(xdg, 'pulsarbar'));
    dirs.push(path.join(xdg, 'com.pulsarbar.desktop'));
    dirs.push(path.join(xdg, 'ai-bar'));
  }
  const files = [];
  for (const dir of dirs) {
    files.push(path.join(dir, 'latest-snapshot.json'));
    files.push(path.join(dir, 'widget-snapshot.json'));
  }
  return files;
}

/**
 * Symlink-safe, FIFO-safe, owner-checked, bounded JSON file read (`O_NOFOLLOW | O_NONBLOCK`).
 */
function safeReadJsonFile(filePath, maxBytes = MAX_SNAPSHOT_BYTES) {
  if (!filePath || typeof filePath !== 'string' || !path.isAbsolute(filePath)) return null;
  let fd = -1;
  try {
    const flags =
      fs.constants.O_RDONLY |
      (fs.constants.O_NOFOLLOW || 0) |
      (fs.constants.O_NONBLOCK || 0);
    fd = fs.openSync(filePath, flags);
    const stat = fs.fstatSync(fd);
    if (!stat.isFile() || stat.size <= 0 || stat.size > maxBytes) return null;
    if (typeof process.geteuid === 'function' && stat.uid !== process.geteuid()) return null;
    const buf = Buffer.allocUnsafe(stat.size);
    let offset = 0;
    while (offset < stat.size) {
      const n = fs.readSync(fd, buf, offset, stat.size - offset, null);
      if (n <= 0) break;
      offset += n;
    }
    return {
      mtimeMs: stat.mtimeMs,
      data: JSON.parse(buf.subarray(0, offset).toString('utf8')),
    };
  } catch {
    return null;
  } finally {
    if (fd >= 0) {
      try {
        fs.closeSync(fd);
      } catch {
        // ignore close error
      }
    }
  }
}

function normalizeSnapshot(raw, nowMs = Date.now()) {
  if (!raw || typeof raw !== 'object') return null;

  const updatedAtMs =
    parseTimestampMs(raw.generatedAt) ||
    parseTimestampMs(raw.updatedAt) ||
    nowMs;

  const providers = [];

  // Format A: macOS WidgetSnapshot (`providers: [{ provider, title, windowTitle, usedPercent, resetsAt }]`)
  if (Array.isArray(raw.providers)) {
    for (const item of raw.providers) {
      if (!item || typeof item !== 'object') continue;
      const id = String(item.provider || item.id || '').toLowerCase();
      if (!SHORT_CODES[id]) continue;
      const used = Number(item.usedPercent ?? item.used);
      if (!Number.isFinite(used)) continue;
      const clampedUsed = Math.max(0, Math.min(100, used));
      providers.push({
        id,
        name: sanitizeInline(item.title || item.name || id, 32),
        shortCode: SHORT_CODES[id],
        windowTitle: sanitizeInline(item.windowTitle || 'Weekly', 36),
        usedPercent: clampedUsed,
        remainingPercent: Math.max(0, 100 - clampedUsed),
        resetsAtMs: parseTimestampMs(item.resetsAt),
      });
    }
  }

  // Format B: Desktop latest-snapshot.json (`accounts: [{ provider, windows: [{ title, used, resetsAt }] }]`)
  if (providers.length === 0 && Array.isArray(raw.accounts)) {
    for (const acct of raw.accounts) {
      if (!acct || typeof acct !== 'object') continue;
      const id = String(acct.provider || '').toLowerCase();
      if (!SHORT_CODES[id]) continue;
      const windows = Array.isArray(acct.windows) ? acct.windows : [];
      const live = windows.filter((w) => {
        const rs = parseTimestampMs(w?.resetsAt);
        return rs == null || rs > nowMs;
      });
      let pool = live.length ? live : windows;
      if (id === 'gemini') {
        const gemOnly = pool.filter((w) => String(w?.title || '').toLowerCase().includes('gemini'));
        if (gemOnly.length) pool = gemOnly;
      }
      let peakWin = null;
      for (const w of pool) {
        const used = Number(w?.used ?? w?.usedPercent);
        if (!Number.isFinite(used)) continue;
        if (!peakWin || used > peakWin.used) {
          peakWin = {
            title: sanitizeInline(w.title || 'Weekly', 36),
            used: Math.max(0, Math.min(100, used)),
            resetsAtMs: parseTimestampMs(w.resetsAt),
          };
        }
      }
      if (!peakWin) continue;
      const existing = providers.find((p) => p.id === id);
      if (!existing || peakWin.used > existing.usedPercent) {
        const entry = {
          id,
          name: sanitizeInline(acct.providerName || id[0].toUpperCase() + id.slice(1), 32),
          shortCode: SHORT_CODES[id],
          windowTitle: peakWin.title,
          usedPercent: peakWin.used,
          remainingPercent: Math.max(0, 100 - peakWin.used),
          resetsAtMs: peakWin.resetsAtMs,
        };
        if (existing) Object.assign(existing, entry);
        else providers.push(entry);
      }
    }
  }

  if (providers.length === 0) return null;

  let peak = providers[0];
  let bestHeadroom = providers[0];
  for (const p of providers) {
    if (p.usedPercent > peak.usedPercent) peak = p;
    if (p.remainingPercent > bestHeadroom.remainingPercent) bestHeadroom = p;
  }

  const sessions24h = Number(raw.localAgents24hSessions ?? raw.claudeCode24hSessions ?? raw.localAgents?.sessions24h ?? 0);
  const tokens24h = Number(raw.localAgents24hTokens ?? raw.claudeCode24hTokens ?? raw.localAgents?.tokens24h ?? 0);
  const apiUsd24h = Number(raw.localAgents24hApiUsd ?? raw.localAgents?.estimatedApiEquivalent24hUsd ?? 0);
  const localAgents =
    Number.isFinite(tokens24h) && tokens24h > 0
      ? {
          sessions24h: Number.isFinite(sessions24h) ? sessions24h : 0,
          tokens24h,
          apiUsd24h: Number.isFinite(apiUsd24h) ? apiUsd24h : 0,
        }
      : null;

  return {
    updatedAtMs,
    providers,
    peak,
    bestHeadroom,
    localAgents,
  };
}

function loadBestSnapshot(customPath = '', nowMs = Date.now()) {
  const candidates = customPath && customPath.trim()
    ? [customPath.trim()]
    : defaultSnapshotCandidates();
  let newest = null;
  for (const file of candidates) {
    const read = safeReadJsonFile(file);
    if (!read) continue;
    const normalized = normalizeSnapshot(read.data, nowMs);
    if (!normalized) continue;
    if (!newest || read.mtimeMs > newest.mtimeMs) {
      newest = { file, mtimeMs: read.mtimeMs, telemetry: normalized };
    }
  }
  return newest;
}

function formatCountdown(targetMs, nowMs = Date.now()) {
  if (!Number.isFinite(targetMs)) return '—';
  const secs = Math.floor((targetMs - nowMs) / 1000);
  if (secs <= 0) return 'Due';
  const mins = Math.ceil(secs / 60);
  if (mins >= 1440) return `${Math.floor(mins / 1440)}d ${Math.floor((mins % 1440) / 60)}h`;
  if (mins >= 60) return `${Math.floor(mins / 60)}h ${mins % 60}m`;
  return `${mins}m`;
}

function formatTokens(n) {
  if (n >= 1e9) return `${(n / 1e9).toFixed(2)}B`;
  if (n >= 1e6) return `${(n / 1e6).toFixed(1)}M`;
  if (n >= 1e3) return `${Math.round(n / 1e3)}k`;
  return String(Math.round(n));
}

function buildStatusBarText(telemetry, settings = {}) {
  if (!telemetry) return '$(pulse) PULSAR';
  const mode = settings.displayMode || 'highest';
  const showUsed = settings.showUsed !== false;
  let chosen = telemetry.peak;
  if (mode === 'best') {
    chosen = telemetry.bestHeadroom;
  } else if (mode === 'pinned' && settings.pinnedProvider) {
    chosen = telemetry.providers.find((p) => p.id === settings.pinnedProvider) || telemetry.peak;
  }
  const val = Math.round(showUsed ? chosen.usedPercent : chosen.remainingPercent);
  const suffix = showUsed ? '%' : '% left';
  return `$(pulse) ${chosen.shortCode} ${val}${suffix}`;
}

function buildTooltipMarkdown(telemetry, settings = {}, nowMs = Date.now()) {
  if (!telemetry) {
    return '**PULSARBAR**\n\nNo local snapshot found yet. Open PULSARBAR desktop or macOS app to start syncing.';
  }
  const showUsed = settings.showUsed !== false;
  const lines = [
    `**PULSARBAR** · ${showUsed ? '% Used' : '% Remaining'}`,
    '',
    '| Provider | Window | Quota | Resets |',
    '| :--- | :--- | ---: | ---: |',
  ];
  for (const p of telemetry.providers) {
    const pct = Math.round(showUsed ? p.usedPercent : p.remainingPercent);
    lines.push(
      `| ${p.name} | ${p.windowTitle} | **${pct}%** | ${formatCountdown(p.resetsAtMs, nowMs)} |`,
    );
  }
  lines.push('');
  lines.push(
    `**Most headroom**: ${telemetry.bestHeadroom.name} (${Math.round(telemetry.bestHeadroom.remainingPercent)}% left)`,
  );
  if (telemetry.localAgents) {
    const la = telemetry.localAgents;
    lines.push(
      `**Local agents (24h)**: ${la.sessions24h} sess · ${formatTokens(la.tokens24h)} tok`,
    );
  }
  lines.push('');
  lines.push('_Click for quick actions · 100% local snapshot_');
  return lines.join('\n');
}

module.exports = {
  MAX_SNAPSHOT_BYTES,
  defaultSnapshotCandidates,
  safeReadJsonFile,
  normalizeSnapshot,
  loadBestSnapshot,
  formatCountdown,
  formatTokens,
  buildStatusBarText,
  buildTooltipMarkdown,
};
