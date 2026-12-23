import type { APIRoute } from 'astro';
import { SITE_CONFIG } from '../config/site';

export const prerender = false;

const LLMS_DIGEST = `# PulsarBar

> Open-source, zero-telemetry menu bar, system tray, and terminal TUI/CLI app that tracks live AI quotas, burn-rate pace ticks, subscription renewals, credit balances, and 26-week local history across 5 AI engines.

## Core Pages
- [Home & Interactive Simulator](https://pulsarbar.dev/): Product overview, playable Flight Deck simulator, Pace Math calculator, and verified GitHub Release downloads.
- [Flight Manual Documentation](https://pulsarbar.dev/docs/): Installation guides, provider setup, multi-account isolation, pace thresholds, 8 native themes, privacy architecture, and build-from-source Makefile instructions.
- [Changelog](https://pulsarbar.dev/changelog/): Full release history synced directly from GitHub \`CHANGELOG.md\`.

## Supported AI Engines
- **Claude (Anthropic)**: 5-hour session, weekly all-models, Sonnet/Opus/Fable model caps, cloud session credits, monthly spend, usage credits, manual resets, automatic billing renewal date (\`claude.ai/settings/billing\`), plus local read-only **Claude Code** session/token/cache-hit/model telemetry from \`~/.claude/projects/**/*.jsonl\`.
- **ChatGPT / Codex (OpenAI)**: Local \`codex app-server\` JSON-RPC for Codex weekly/5-hour limits, GPT reserve limits, credits, and expiring manual full-reset vouchers, plus O(1)-RAM local **Codex CLI** session/token/per-repo telemetry from \`~/.codex/sessions/**/*.jsonl\`.
- **Gemini / Antigravity (Google)**: Passive read-only \`agy usage --json\` across separate Gemini Models and Claude & GPT Partner buckets.
- **Grok (xAI)**: Isolated sign-in window (\`grok.com/dashboard/usage\`) tracking Weekly SuperGrok Limit, Grok Build Models, Other Models, Think, Heavy, DeepSearch, Extra Usage Credits, and billing renewal (\`grok.com/dashboard/billing\`).
- **AMP Code (Sourcegraph)**: Read-only \`amp usage --no-color\` and 8–26 week \`--details\` cost, token, and Orb compute-hour history with native OS Keychain / keyring token storage.
- **OpenRouter API Credit Watch & GitHub Copilot (Optional)**: Opt-in Keychain/keyring-stored OpenRouter API key tracking credit caps and weekly/monthly spend, plus read-only GitHub Copilot premium-request & chat quota via your existing local \`gh\` CLI (\`pulsarbar --copilot\` and MCP \`pulsarbar_copilot_quota\`, zero tokens stored).
- **Local Coding Agents Telemetry**: Zero-network, symlink-safe scanners across macOS, Desktop, CLI, and Raycast for **Claude Code** (\`~/.claude/projects/**/*.jsonl\`), **Codex CLI** (\`~/.codex/sessions/**/*.jsonl\`), **Gemini CLI** (\`~/.gemini/tmp/*/chats/session-*.json[l]\`), and **OpenCode** (legacy JSON + v2 read-only SQLite \`~/.local/share/opencode/opencode.db\`).

## Platforms & Architecture
- **macOS (14+)**: Pure Swift 6 + SwiftUI menu bar app (\`dists/PULSARBAR-0.6.2-macos-arm64.dmg\`, macOS 26 Liquid Glass ready) with native **WidgetKit Desktop Widgets** (Small, Medium & Large with live reset countdowns), customizable live menu bar readouts (icon only, dual 5h+7d bars, highest pressure %, pinned provider %), native **Apple Shortcuts** App Intents & \`pulsarbar://\` deep links, global shortcuts (\`⌥⌘P\` dashboard, \`⌥⌘W\` floating desktop widget HUD), optional **Monthly AI Budget Cap** & **Display Currency**, opt-in deduped OS notifications with **Quiet Hours** and per-account **Snooze until reset**, native \`SMAppService\` Launch at Login, All-Providers 8W/12W/26W heatmap, **Upcoming Resets & Renewals** timeline with RFC 5545 \`.ics\` export, **Weekly Markdown Digest**, **Most Headroom** picker, Plan Right-Sizing ROI & Burn Rhythm, Top Local Coding Projects (Claude Code + Codex CLI + Gemini CLI + OpenCode), zero-cloud multi-machine folder sync, cross-platform JSON Import/Merge, CSV/JSON export, and manual \`SHA256SUMS\` update check.
- **Windows (x64)**: ~4 MB Rust + Tauri v2 NSIS installer (\`setup.exe\`) and portable \`.zip\` with always-on-top pin mode, native toast notifications with Quiet Hours & snooze, Upcoming Resets & \`.ics\` export, Weekly Markdown Digest, zero-cloud folder sync, Plan Right-Sizing ROI, Monthly Budget Caps & Display Currency, and cross-platform JSON Import/Merge.
- **Ubuntu / Debian (amd64)**: ~3.7 MB Rust + Tauri v2 \`.deb\` package.
- **Omarchy / Arch Linux (x86_64)**: ~3.6 MB Rust + Tauri v2 \`.pkg.tar.zst\` package with dynamic Omarchy palette sync.
- **Terminal TUI / CLI (\`pulsarbar\`)**: 3–6 MB Rust + Ratatui standalone binary for macOS Universal, static Linux \`musl\` (x64 & arm64), and Windows — featuring a cosmic Braille Pulsar hero banner, twinkling starfield (\`a\` to pause motion), 5 interactive pages (Usage, History, Insights, Agents, Resets) + Help, 8W/12W/26W peak intensity heatmap (\`w\` key / \`--weeks\`), inline sparklines, status-bar, metrics & prompt presets (\`--format claude-statusline|prometheus|waybar|sketchybar|tmux|starship|prompt\`), local coding-agent breakdown reports (\`--agents daily|projects|models --days 1..30\`), read-only GitHub Copilot quota check (\`--copilot\`), threshold/reset watcher with zero-shell local executable hooks & HTTPS webhooks (\`--watch\`), on-demand HTTPS provider incident status check (\`--status\`), reset timeline & RFC 5545 calendar export (\`--resets\`, \`--ics\`), headroom picker (\`--best\`), share-safe Weekly Markdown Digest (\`--digest\`), POSIX threshold exit codes (\`--check --warn-at 80 --crit-at 95\`), a strictly read-only 8-tool stdio **MCP server** (\`--mcp\`, including \`pulsarbar_agents_daily\` and \`pulsarbar_copilot_quota\`), \`44×10\` compact fallback, and \`NO_COLOR\` support.
- **Raycast & VS Code / Cursor Extensions (\`apps/raycast\`, \`apps/vscode\`)**: Native Raycast v2.16+ Root Search widgets for macOS & Windows (\`Widget.Gauges\`, \`Widget.Charts\`, \`Widget.Stats\` for Claude Code, Codex CLI, Gemini CLI & OpenCode, \`Widget.List\`) plus a zero-dependency VS Code / Cursor / Antigravity status-bar extension—zero network, strictly local \`O_NOFOLLOW\` reads.
- **Privacy**: Zero backend servers, zero analytics SDKs, 26-week local JSON history with sanitized CSV/JSON export & cross-platform merge, native OS Keychain / \`libsecret\` / Windows Credential Manager credential storage, and a tray interface restricted to local IPC.
`;

export const GET: APIRoute = () => {
  if (!SITE_CONFIG.seo.allowIndexing) {
    return new Response('Not Found', {
      status: 404,
      headers: {
        'Content-Type': 'text/plain; charset=utf-8',
        'Cache-Control': 'no-store',
        'X-Robots-Tag': 'noindex, nofollow, noarchive, nosnippet, noai, noimageai',
        'TDM-Reservation': '1',
        'X-Content-Type-Options': 'nosniff',
        'Referrer-Policy': 'no-referrer',
        'Strict-Transport-Security': 'max-age=31536000; includeSubDomains',
      },
    });
  }

  return new Response(LLMS_DIGEST, {
    headers: {
      'Content-Type': 'text/plain; charset=utf-8',
      'Cache-Control': 'public, max-age=3600',
      'X-Content-Type-Options': 'nosniff',
      'Referrer-Policy': 'no-referrer',
      'Strict-Transport-Security': 'max-age=31536000; includeSubDomains',
    },
  });
};
