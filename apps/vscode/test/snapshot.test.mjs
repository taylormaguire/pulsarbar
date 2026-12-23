import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const snap = require('../src/snapshot.js');

test('decodes Desktop latest-snapshot.json, filters Gemini 3P, and builds status bar & tooltip', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pulsarbar-vscode-'));
  try {
    const now = Date.now();
    const future = new Date(now + 4 * 3600 * 1000).toISOString();
    const file = path.join(dir, 'latest-snapshot.json');
    fs.writeFileSync(
      file,
      JSON.stringify({
        generatedAt: new Date(now).toISOString(),
        accounts: [
          {
            provider: 'claude',
            providerName: 'Claude',
            windows: [{ title: 'All models · Weekly', used: 42, resetsAt: future }],
          },
          {
            provider: 'gemini',
            providerName: 'Gemini / Antigravity',
            windows: [
              { title: 'Gemini · Weekly', used: 18, resetsAt: future },
              { title: 'Claude / GPT · Weekly', used: 99, resetsAt: future },
            ],
          },
          {
            provider: 'grok',
            providerName: 'Grok',
            windows: [{ title: 'Grok | [evil](x)\nWeekly', used: 84, resetsAt: future }],
          },
        ],
        localAgents: { sessions24h: 6, tokens24h: 24_800_000 },
      }),
    );

    const loaded = snap.loadBestSnapshot(file, now);
    assert.ok(loaded);
    assert.equal(loaded.telemetry.peak.id, 'grok');
    assert.equal(loaded.telemetry.peak.usedPercent, 84);
    // Gemini 3P partner window (99%) must not shadow native Gemini (18%)
    assert.equal(loaded.telemetry.bestHeadroom.id, 'gemini');
    assert.equal(loaded.telemetry.bestHeadroom.remainingPercent, 82);

    assert.equal(snap.buildStatusBarText(loaded.telemetry, { displayMode: 'highest', showUsed: true }), '$(pulse) GRK 84%');
    assert.equal(snap.buildStatusBarText(loaded.telemetry, { displayMode: 'best', showUsed: false }), '$(pulse) GEM 82% left');
    assert.equal(
      snap.buildStatusBarText(loaded.telemetry, { displayMode: 'pinned', pinnedProvider: 'claude', showUsed: true }),
      '$(pulse) CLD 42%',
    );

    const md = snap.buildTooltipMarkdown(loaded.telemetry, { showUsed: true }, now);
    assert.ok(md.includes('**Most headroom**: Gemini / Antigravity (82% left)'));
    assert.ok(md.includes('24.8M tok'));
    assert.ok(!md.includes('[evil](x)'));
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('decodes macOS widget-snapshot.json with Apple CFAbsoluteTime and rejects symlinks & oversized files', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'pulsarbar-vscode-mac-'));
  try {
    const now = Date.now();
    const appleReset = (now + 7200 * 1000) / 1000 - 978307200;
    const realFile = path.join(dir, 'widget-snapshot.json');
    fs.writeFileSync(
      realFile,
      JSON.stringify({
        updatedAt: now / 1000 - 978307200,
        providers: [
          { provider: 'codex', title: 'ChatGPT / Codex', windowTitle: 'Codex · Weekly', usedPercent: 26, resetsAt: appleReset },
        ],
        localAgents24hSessions: 3,
        localAgents24hTokens: 9_200_000,
      }),
    );

    const loaded = snap.loadBestSnapshot(realFile, now);
    assert.ok(loaded);
    assert.equal(loaded.telemetry.providers[0].shortCode, 'CDX');
    assert.equal(loaded.telemetry.localAgents.sessions24h, 3);
    assert.equal(snap.formatCountdown(loaded.telemetry.providers[0].resetsAtMs, now), '2h 0m');

    if (process.platform !== 'win32') {
      const linkFile = path.join(dir, 'symlink-snapshot.json');
      fs.symlinkSync(realFile, linkFile);
      assert.equal(snap.safeReadJsonFile(linkFile), null);
    }

    const hugeFile = path.join(dir, 'huge.json');
    fs.writeFileSync(hugeFile, 'x'.repeat(snap.MAX_SNAPSHOT_BYTES + 16));
    assert.equal(snap.safeReadJsonFile(hugeFile), null);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
