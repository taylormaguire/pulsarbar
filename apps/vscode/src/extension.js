'use strict';

const fs = require('node:fs');
const path = require('node:path');
const vscode = require('vscode');
const {
  defaultSnapshotCandidates,
  loadBestSnapshot,
  formatCountdown,
  buildStatusBarText,
  buildTooltipMarkdown,
} = require('./snapshot');

let statusBarItem = null;
let pollTimer = null;
let watchers = [];
let latestResult = null;

function readSettings() {
  const cfg = vscode.workspace.getConfiguration('pulsarbar');
  return {
    displayMode: cfg.get('displayMode', 'highest'),
    pinnedProvider: cfg.get('pinnedProvider', 'claude'),
    showUsed: cfg.get('showUsed', true),
    refreshSeconds: Math.max(5, Math.min(300, Number(cfg.get('refreshSeconds', 15)) || 15)),
    snapshotPath: String(cfg.get('snapshotPath', '') || ''),
  };
}

function updateStatusBar() {
  if (!statusBarItem) return;
  const settings = readSettings();
  latestResult = loadBestSnapshot(settings.snapshotPath);
  const telemetry = latestResult ? latestResult.telemetry : null;

  statusBarItem.text = buildStatusBarText(telemetry, settings);
  const md = new vscode.MarkdownString(buildTooltipMarkdown(telemetry, settings));
  md.isTrusted = false;
  statusBarItem.tooltip = md;

  if (telemetry && telemetry.peak.usedPercent >= 95) {
    statusBarItem.backgroundColor = new vscode.ThemeColor('statusBarItem.errorBackground');
  } else if (telemetry && telemetry.peak.usedPercent >= 85) {
    statusBarItem.backgroundColor = new vscode.ThemeColor('statusBarItem.warningBackground');
  } else {
    statusBarItem.backgroundColor = undefined;
  }
  statusBarItem.show();
}

function resetWatchers() {
  for (const w of watchers) {
    try {
      w.close();
    } catch {
      // ignore
    }
  }
  watchers = [];

  const settings = readSettings();
  const candidates = settings.snapshotPath.trim()
    ? [settings.snapshotPath.trim()]
    : defaultSnapshotCandidates();
  const dirs = new Set(candidates.map((p) => path.dirname(p)));

  for (const dir of dirs) {
    try {
      if (!fs.existsSync(dir)) continue;
      let debounce = null;
      const watcher = fs.watch(dir, (_event, filename) => {
        if (filename && !String(filename).endsWith('snapshot.json')) return;
        if (debounce) clearTimeout(debounce);
        debounce = setTimeout(() => updateStatusBar(), 150);
      });
      watchers.push(watcher);
    } catch {
      // Directory missing or watcher limit reached; fallback poll timer still runs.
    }
  }

  if (pollTimer) clearInterval(pollTimer);
  pollTimer = setInterval(updateStatusBar, settings.refreshSeconds * 1000);
}

async function showQuickPick() {
  updateStatusBar();
  const telemetry = latestResult ? latestResult.telemetry : null;
  const settings = readSettings();
  const showUsed = settings.showUsed !== false;
  const items = [];

  if (telemetry) {
    items.push({
      label: `$(star-full) Most Headroom: ${telemetry.bestHeadroom.name}`,
      description: `${Math.round(telemetry.bestHeadroom.remainingPercent)}% left · ${telemetry.bestHeadroom.windowTitle}`,
      action: 'copyBest',
    });
    for (const p of telemetry.providers) {
      const pct = Math.round(showUsed ? p.usedPercent : p.remainingPercent);
      items.push({
        label: `$(pulse) ${p.name}`,
        description: `${pct}% ${showUsed ? 'used' : 'left'} · ${p.windowTitle} · resets ${formatCountdown(p.resetsAtMs)}`,
        action: 'noop',
      });
    }
  } else {
    items.push({
      label: '$(info) No local PULSARBAR snapshot found',
      description: 'Start PULSARBAR to populate local readings',
      action: 'openApp',
    });
  }

  items.push(
    { label: '$(window) Open PULSARBAR Dashboard', description: 'pulsarbar://open', action: 'openApp' },
    { label: '$(pin) Toggle Floating Widget HUD (macOS)', description: 'pulsarbar://hud', action: 'toggleHUD' },
    { label: '$(refresh) Refresh Snapshot Now', description: 'Re-read local snapshot file', action: 'refresh' },
  );

  const pick = await vscode.window.showQuickPick(items, {
    title: 'PULSARBAR — AI Quota Radar',
    placeHolder: 'Inspect live AI quotas or pick an action',
  });
  if (!pick) return;
  if (pick.action === 'copyBest' && telemetry) {
    await vscode.env.clipboard.writeText(telemetry.bestHeadroom.id);
    vscode.window.showInformationMessage(`Copied '${telemetry.bestHeadroom.id}' to clipboard.`);
  } else if (pick.action === 'openApp') {
    await vscode.env.openExternal(vscode.Uri.parse('pulsarbar://open'));
  } else if (pick.action === 'toggleHUD') {
    await vscode.env.openExternal(vscode.Uri.parse('pulsarbar://hud'));
  } else if (pick.action === 'refresh') {
    updateStatusBar();
  }
}

function activate(context) {
  statusBarItem = vscode.window.createStatusBarItem(vscode.StatusBarAlignment.Right, 95);
  statusBarItem.command = 'pulsarbar.showQuickPick';

  context.subscriptions.push(
    statusBarItem,
    vscode.commands.registerCommand('pulsarbar.showQuickPick', showQuickPick),
    vscode.commands.registerCommand('pulsarbar.refresh', updateStatusBar),
    vscode.commands.registerCommand('pulsarbar.openApp', () =>
      vscode.env.openExternal(vscode.Uri.parse('pulsarbar://open')),
    ),
    vscode.commands.registerCommand('pulsarbar.toggleHUD', () =>
      vscode.env.openExternal(vscode.Uri.parse('pulsarbar://hud')),
    ),
    vscode.commands.registerCommand('pulsarbar.copyBestHeadroom', async () => {
      updateStatusBar();
      const id = latestResult?.telemetry?.bestHeadroom?.id;
      if (id) {
        await vscode.env.clipboard.writeText(id);
        vscode.window.showInformationMessage(`PULSARBAR Most Headroom: ${id}`);
      } else {
        vscode.window.showInformationMessage('PULSARBAR: No local quota snapshot available.');
      }
    }),
    vscode.workspace.onDidChangeConfiguration((e) => {
      if (e.affectsConfiguration('pulsarbar')) {
        resetWatchers();
        updateStatusBar();
      }
    }),
  );

  resetWatchers();
  updateStatusBar();
}

function deactivate() {
  if (pollTimer) clearInterval(pollTimer);
  pollTimer = null;
  for (const w of watchers) {
    try {
      w.close();
    } catch {
      // ignore
    }
  }
  watchers = [];
}

module.exports = { activate, deactivate };
