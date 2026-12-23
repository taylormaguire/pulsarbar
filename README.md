<div align="center">

# PULSARBAR

### Orbital telemetry for every AI limit.

**One fast, zero-telemetry menu bar app, desktop widget suite, Raycast extension, VS Code status bar, and cosmic terminal TUI/CLI for Claude, ChatGPT / Codex, Gemini / Antigravity, Grok, AMP Code, GitHub Copilot, local coding agents, and OpenRouter credits.**

[![Version](https://img.shields.io/badge/version-0.6.1-6CB6FF?style=flat-square)](CHANGELOG.md)
[![License: MIT](https://img.shields.io/badge/license-MIT-10A37F?style=flat-square)](LICENSE)
[![CI](https://github.com/taylormaguire/pulsarbar/actions/workflows/ci.yml/badge.svg)](https://github.com/taylormaguire/pulsarbar/actions/workflows/ci.yml)
[![Platforms](https://img.shields.io/badge/platforms-macOS%20%7C%20Windows%20%7C%20Linux%20%7C%20CLI%20%7C%20Raycast%20%7C%20VS%20Code-A78BFA?style=flat-square)](#downloads)
[![Telemetry](https://img.shields.io/badge/telemetry-zero-27C93F?style=flat-square)](SECURITY.md)

[Downloads](#downloads) · [AI Providers & Agents](#01--five-ai-engines-four-local-agents--companions) · [Burn Velocity](#02--burn-velocity-pace-math--alerts) · [Widgets, Raycast & VS Code](#03--everywhere-you-glance-apps-widgets-raycast--editors) · [Terminal TUI, CLI & MCP](#04--cosmic-terminal-tui-cli--8-tool-mcp-server) · [26-Week History & Privacy](#05--26-week-honest-history-zero-cloud-sync--privacy) · [Build from Source](#06--monorepo--build-from-source)

<br />

<img src="website/public/og-image.png" alt="PULSARBAR — Orbital telemetry for every AI limit across macOS, Windows, Linux, Widgets, Raycast, and Terminal TUI" width="100%" />

</div>

---

## Downloads

Prebuilt binaries and installers for every supported platform are published on [**GitHub Releases (`v0.6.1`)**](https://github.com/taylormaguire/pulsarbar/releases/latest) alongside a unified [`SHA256SUMS`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/SHA256SUMS) manifest. Building locally with `make build-all` writes the exact same files into the root `dists/` folder (excluded from Git).

| Surface | Platform | Download | Size | Runtime / Notes |
| :--- | :--- | :--- | ---: | :--- |
| **Menu Bar + Widgets** | **macOS 14+ (Apple Silicon)** | [`PULSARBAR-0.6.1-macos-arm64.dmg`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/PULSARBAR-0.6.1-macos-arm64.dmg) | 4.3 MB | Pure Swift 6 + SwiftUI · WidgetKit Desktop Widgets · macOS 26 Liquid Glass ready |
| **Desktop Tray** | **Windows 10/11 (x64 Installer)** | [`PULSARBAR-0.6.1-windows-x64-setup.exe`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/PULSARBAR-0.6.1-windows-x64-setup.exe) | 4.3 MB | Rust + Tauri v2 · NSIS setup · System WebView2 |
| **Desktop Tray** | **Windows 10/11 (x64 Portable)** | [`PULSARBAR-0.6.1-windows-x64-portable.zip`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/PULSARBAR-0.6.1-windows-x64-portable.zip) | 3.3 MB | Extract and run `PULSARBAR.exe` without installing |
| **Desktop Tray** | **Ubuntu / Debian (amd64)** | [`PULSARBAR-0.6.1-ubuntu-amd64.deb`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/PULSARBAR-0.6.1-ubuntu-amd64.deb) | 4.1 MB | `sudo apt install ./PULSARBAR-0.6.1-ubuntu-amd64.deb` |
| **Desktop Tray** | **Omarchy / Arch Linux (x86_64)** | [`PULSARBAR-0.6.1-omarchy-x86_64.pkg.tar.zst`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/PULSARBAR-0.6.1-omarchy-x86_64.pkg.tar.zst) | 4.0 MB | `sudo pacman -U ./PULSARBAR-0.6.1-omarchy-x86_64.pkg.tar.zst` · Auto Omarchy palette sync |
| **Desktop Tray** | **Linux Standalone (x64 ELF)** | [`ai-bar-linux-x64`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/ai-bar-linux-x64) | 9.9 MB | `chmod +x ./ai-bar-linux-x64 && ./ai-bar-linux-x64` |
| **Terminal TUI / CLI** | **macOS Universal (arm64 + x64)** | [`pulsarbar-macos-universal`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/pulsarbar-macos-universal) | 7.7 MB | Rust + Ratatui TUI · 9 status-bar/metrics formats · `--watch` · 8-tool MCP server |
| **Terminal TUI / CLI** | **Linux Static `musl` (x64)** | [`pulsarbar-linux-x64`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/pulsarbar-linux-x64) | 4.5 MB | Zero-glibc static binary for servers, containers, SSH & tmux |
| **Terminal TUI / CLI** | **Linux Static `musl` (ARM64)** | [`pulsarbar-linux-arm64`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/pulsarbar-linux-arm64) | 3.7 MB | Zero-glibc static binary for Apple Silicon Linux VMs, Graviton & Raspberry Pi |
| **Terminal TUI / CLI** | **Windows (x64)** | [`pulsarbar-windows-x64.exe`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/pulsarbar-windows-x64.exe) | 4.1 MB | Standalone Windows console TUI / CLI / MCP binary |
| **Launcher Widgets** | **Raycast v2.16+ (macOS & Windows)** | [`PULSARBAR-0.6.1-raycast.zip`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/PULSARBAR-0.6.1-raycast.zip) | 172 KB | 4 Root Search widgets (`Gauges`, `Charts`, `Stats`, `List`) + Dashboard & Digest commands |
| **Editor Status Bar** | **VS Code / Cursor / Windsurf / Antigravity** | [`PULSARBAR-0.6.1-vscode.vsix`](https://github.com/taylormaguire/pulsarbar/releases/latest/download/PULSARBAR-0.6.1-vscode.vsix) | 9.2 KB | `code --install-extension PULSARBAR-0.6.1-vscode.vsix` · Zero npm deps · Zero network |

```bash
# Verify any downloaded release file against SHA256SUMS
shasum -a 256 -c SHA256SUMS --ignore-missing
```

> Package manager templates also live in [`packaging/homebrew/`](packaging/homebrew/), [`packaging/aur/`](packaging/aur/), and [`packaging/winget/`](packaging/winget/).

---

## 01 / Five AI Engines, Four Local Agents & Companions

Real provider quotas—not guesswork—plus multi-account isolation so personal, work, and client subscriptions sit cleanly side by side.

### Core Subscription Engines

| Provider | Vendor | What PulsarBar Tracks | Local Auth & Isolation |
| :--- | :--- | :--- | :--- |
| **Claude** | Anthropic | 5-hour session, weekly all-models, model caps (Sonnet / Opus / Fable), cloud session credits, monthly spend, usage credits on/off, manual resets, detected plan (`Pro`, `Max 5x`, `Max 20x`, `Ultra`), automatic billing renewal (`claude.ai/settings/billing`) | Isolated per-account persistent WebView store (`WKWebsiteDataStore` / private Tauri profile); zero shared cookies |
| **ChatGPT / Codex** | OpenAI | Codex 5-hour & weekly limits, GPT reserve limits, usage credits, expiring manual full-reset vouchers, plan badge | Local JSON-RPC to `codex app-server` (`account/rateLimits/read`); private `0700` `CODEX_HOME` for extra accounts |
| **Gemini / Antigravity** | Google | Separate **Gemini Models** and **Claude & GPT Partner** buckets across 5-hour & weekly windows (partner caps never shadow Gemini headroom) | Passive read-only `agy usage --json`; isolated `ANTIGRAVITY_GEMINI_DIR` for extra accounts |
| **Grok** | xAI | Weekly SuperGrok Limit, Grok Build Models, Other Models, Think, Heavy, DeepSearch, Extra Usage Credits, automatic billing renewal (`grok.com/dashboard/billing`) | Dedicated per-account WebView store locked to `grok.com/dashboard/{usage,billing}` |
| **AMP Code** | Sourcegraph | Personal & workspace USD balances, Agent allowance, included Orb compute hours, plus 8–26 week historical cost, tokens & Orb hours | Read-only `amp usage --no-color` & `--details`; secondary tokens stored strictly in OS Keychain / Credential Manager / `libsecret` |

### Zero-Network Local Coding Agent Telemetry

Streaming O(1)-RAM, `O_NOFOLLOW | O_NONBLOCK`, owner-checked, `(mtime, size)`-cached scanners across **macOS, Desktop, CLI, and Raycast**—zero network calls, zero conversation text retained:

| Local Agent | Source Path | Metrics Surfaced |
| :--- | :--- | :--- |
| **Claude Code** | `~/.claude/projects/**/*.jsonl` | 24h / 7d / 30d sessions, input/output/cache tokens, cache hit %, model mix, per-repo ranking, est. API equivalent |
| **Codex CLI** | `~/.codex/sessions/YYYY/MM/DD/*.jsonl` | Fast head+tail `lseek` scan with directory date pruning (handles 150 MB+ rollouts in `<1 ms`), per-repo & model breakdown |
| **Gemini CLI** | `~/.gemini/tmp/*/chats/session-*.json[l]` | Session, token, thought-token, cache hit, per-repo & model telemetry |
| **OpenCode** | `~/.local/share/opencode/storage/message/**/*.json` & v2 SQLite `~/.local/share/opencode/opencode.db` | Legacy JSON + native read-only WAL-aware SQLite (`SQLITE_OPEN_READONLY` on macOS, `sqlite3 -readonly -json` in Rust) |

### Optional Companions

- **GitHub Copilot Quota (`--copilot` & MCP `pulsarbar_copilot_quota`)**: Queries `/copilot_internal/user` for Premium Requests, Copilot Chat, and Inline Completions via your already-signed-in local `gh` CLI—**zero GitHub tokens stored in PulsarBar**.
- **OpenRouter API Credit Watch**: Opt-in tracking for remaining API credit caps and weekly/monthly API spend alongside subscriptions—API key stored strictly in OS Keychain / Credential Manager / `libsecret` and scrubbed from memory after use.

---

## 02 / Burn Velocity, Pace Math & Alerts

**Percentages lie. Burn velocity tells the truth.** `60%` used on Monday is a warning; on Friday it's paid headroom.

Every active quota bar renders a vertical **on-pace tick** showing elapsed time in the reset window:

```text
Elapsed %         = (Now − WindowStart) / WindowDuration × 100
Pace Delta (Δ)    = Used % − Elapsed %
Projected Run-Out = Now + ((100 − Used %) / Used %) × ElapsedTime
```

| Signal | Default Threshold | Behavior |
| :--- | :--- | :--- |
| **Moving too fast** | `Δ ≥ +10 pts` | Amber highlight + subtle menu bar dot + projected run-out time before reset |
| **Nominal orbit** | `-14 to +9 pts` | Stays silent to eliminate alert fatigue |
| **Going unused** | `Δ ≤ -15 pts` (after `20%` elapsed) | Cryo-blue indicator surfacing surplus paid capacity before window reset |
| **Expiring vouchers** | `≤ 7 days left` | Highlights expiring manual full-reset vouchers & credits before they lapse |

- **Most Headroom Ranker**: Ranks every connected subscription by highest remaining headroom (treating Gemini models & Antigravity 3P partner pools independently) across macOS, Desktop, Raycast, VS Code, CLI (`--best`), and MCP (`pulsarbar_best_provider`).
- **Opt-In Local OS Alerts**: Deduplicated once per reset cycle across macOS, Windows, and Linux for configurable warning thresholds (`50%–95%`), `100%` limit reached, **the moment a depleted limit resets**, and expiring vouchers (`≤ 48h`), with configurable **Quiet Hours** (midnight wrap-around) and right-click **Snooze until reset** per account.
- **Budgets & Plan Right-Sizing**: Set optional per-account monthly subscription costs, a **Monthly AI Budget Cap**, and **Display Currency** (`USD`, `EUR`, `GBP`, `CAD`, `AUD`, `JPY`). History flags **Frequently bottlenecked**, **Likely over-provisioned**, or **Well-sized** plans and charts your day-of-week & time-of-day **Burn Rhythm**.

---

## 03 / Everywhere You Glance: Apps, Widgets, Raycast & Editors

### macOS Native App (`apps/macos` — Swift 6 + SwiftUI)
- **4 Menu Bar Readout Modes**: *Icon only*, *Dual bars (5h + 7d)* stacked template glyph, *Highest pressure %*, or *Pinned provider %* (respects `% used` / `% left`).
- **Native macOS WidgetKit Desktop & Notification Center Widgets**: Sandboxed `PULSARBARWidget.appex` in **Small**, **Medium**, and **Large** sizes with live `Text(resetsAt, style: .relative)` countdowns, Most Headroom pick, and 24h Local Agents summary backed by a zero-PII `widget-snapshot.json`.
- **Floating Desktop Widget HUD (`⌥⌘W`) & Global Hotkey (`⌥⌘P`)**: Summon the Flight Deck or pin a translucent floating HUD from any app via Carbon hotkeys (zero Accessibility permissions required).
- **Apple Shortcuts (`AppIntents`) & `pulsarbar://` Deep Links**: Native Shortcuts actions (*Get Most AI Headroom*, *Get AI Usage Summary*, *Toggle Floating HUD*, *Refresh Usage*) and allowlisted URLs (`pulsarbar://open`, `hud`, `history`, `refresh`).
- **Native `SMAppService` Launch at Login** & **macOS 26 Tahoe Liquid Glass** ready.

### Windows & Linux Desktop (`apps/desktop` — ~3–4 MB Rust + Tauri v2)
- Ships as a **4.3 MB Windows NSIS installer**, **3.3 MB portable ZIP**, **4.1 MB Ubuntu/Debian `.deb`**, **4.0 MB Omarchy/Arch `.pkg.tar.zst`** (with automatic live Omarchy system palette sync), and standalone Linux ELF.
- **Always-on-top Pin mode**, compact `latest-snapshot.json` writer for `<5 ms` CLI/editor/Raycast reads, keyboard navigation (`Ctrl/⌘+R`, `1`/`2`/`3`, `u`), autostart, and manual `SHA256SUMS`-verified update checks.

### Raycast v2.16+ Root Search Widgets (`apps/raycast` — macOS & Windows)
4 native glanceable Root Search widgets + 2 commands, zero network, `O_NOFOLLOW` local reads:
- **AI Usage Limits** (`Widget.Gauges`): Ring (with provider icons) or precision Dial modes, pressure or brand colors, Gemini vs 3P partner split.
- **Quota Burn Trends** (`Widget.Charts`): 7-day or 24-hour burn charts with honest `null` offline gaps and an `80%` threshold marker.
- **Local Coding Agents** (`Widget.Stats`): Unified 24h / 7d sessions, tokens, cache hit %, API equivalent, and top repository across Claude Code, Codex CLI, Gemini CLI & OpenCode.
- **Resets & Most Headroom** (`Widget.List`): Highest-headroom recommendation + chronological upcoming resets and expiring vouchers.
- **Commands**: *AI Usage Dashboard* & *Copy Weekly Digest*.

### VS Code / Cursor / Windsurf / Antigravity (`apps/vscode`)
- **Zero runtime npm dependencies**, **zero network calls** (`O_NOFOLLOW` + owner-UID verified reads of `latest-snapshot.json` / `widget-snapshot.json`).
- Live status-bar indicator (`highest`, `pinned`, or `best` headroom mode), hover Markdown tooltip, rich QuickPick breakdown, and commands to refresh, open the desktop app, toggle the macOS Floating HUD, or copy the Most Headroom provider.

### 8 Native Themes
Switch live in the popover footer or `Settings → Appearance`:

| Theme | Family | Style |
| :--- | :--- | :--- |
| **Pulsar + Spectrum** | Dark · Night-Flight + Tint | Obsidian starfield sky with chromatic provider washes on each card |
| **Pulsar** | Dark · Night-Flight | Deep-space starfield canvas with concentric orbital rings |
| **Omarchy + Spectrum** | Dark · Dynamic Palette + Tint | Crisp 6px surfaces syncing automatically with your Omarchy theme + provider tints |
| **Omarchy** | Dark · Dynamic Palette | Architectural borders synced live to your Omarchy Linux system palette |
| **Spectrum + Glass** | Adaptive · Tinted Glass | Native macOS 26 Liquid Glass / frosted glass with provider color washes |
| **Glass** | Adaptive · Liquid Glass | Pure translucent Liquid Glass / system frosted surface |
| **Spectrum** | Adaptive · Light & Dark | Clean opaque cards with chromatic identity accents |
| **Flat** | Adaptive · Light & Dark | Distraction-free matte surfaces matching OS appearance |

---

## 04 / Cosmic Terminal TUI, CLI & 8-Tool MCP Server

`pulsarbar` (`apps/cli`) is a standalone **3–7 MB Rust + Ratatui** binary for macOS Universal, static Linux `musl` (x64 & ARM64), and Windows. Built for SSH, tmux splits (auto-scales down to `44×10` compact mode), status bars, scripts, and AI coding agents.

<p align="center">
  <img src="website/public/tui/usage.webp" alt="PulsarBar cosmic terminal TUI Usage view showing Braille Pulsar emblem, twinkling starfield, provider cards, gradient pace bars, and reset countdowns" width="100%" />
</p>

<details>
<summary><strong>More Terminal TUI Views (History 8W/12W/26W Heatmap · Pace Insights · Keyboard Help)</strong></summary>

<br />

| History (`2` · `w` for 8W / 12W / 26W) | Insights (`3`) |
| :---: | :---: |
| <img src="website/public/tui/history.webp" alt="PulsarBar TUI History view" width="100%" /> | <img src="website/public/tui/insights.webp" alt="PulsarBar TUI Insights view" width="100%" /> |

<p align="center">
  <img src="website/public/tui/help.webp" alt="PulsarBar TUI Keyboard Shortcuts and Telemetry Guide" width="80%" />
</p>

</details>

**Interactive TUI keys**: `1–5` / `Tab` (Usage · History · Insights · Agents · Resets) · `w` (cycle History `8W / 12W / 26W`) · `u` (`% used` ↔ `% left`) · `d` (relative ↔ local dates) · `a` (pause starfield motion) · `r` (refresh) · `?` (help) · `q` (quit) · respects `NO_COLOR`.

### Scriptable CLI, Status Bars, Metrics, Copilot & `--watch`

```bash
# Interactive cosmic TUI (offline demo, local desktop history, or live CLI query)
pulsarbar --demo
pulsarbar                                # reads local history instantly (zero network)
pulsarbar --live                         # queries signed-in codex, agy & amp CLIs directly
pulsarbar --history --weeks 12 --once    # plain-text 12-week peaks, sparklines & AMP Orb hours

# Headroom routing, digests, local agents (4 agents), calendar export & Copilot quota
pulsarbar --best                         # prints provider ID with most headroom (--json)
pulsarbar --digest                       # share-safe Weekly Markdown Digest (zero repo names/PII)
pulsarbar --agents daily --days 7        # daily | projects | models (--days 1..30, --json)
pulsarbar --resets                       # chronological upcoming resets & expiring vouchers (--json)
pulsarbar --ics > ai-resets.ics          # standards-compliant RFC 5545 calendar export
pulsarbar --copilot                      # read-only GitHub Copilot quota via local gh CLI (--json)
pulsarbar --status                       # on-demand HTTPS provider incident status check (--json)

# Status-bar, prompt & observability presets (<5 ms via compact latest-snapshot.json)
pulsarbar --format claude-statusline     # drop-in Claude Code statusLine (model, ctx %, 5h/7d quota)
pulsarbar --format prometheus            # Prometheus / OpenMetrics gauges for local Grafana
pulsarbar --format waybar                # JSON custom module (text, alt, class, percentage, tooltip)
pulsarbar --format sketchybar            # shell-sanitized single-line key=value output
pulsarbar --format tmux                  # colorized #[fg=...] tmux status-right segment
pulsarbar --format starship              # clean shell prompt segment (also: --format prompt)

# Threshold exit codes & continuous watcher with zero-shell local hooks or HTTPS webhooks
pulsarbar --check --warn-at 80 --crit-at 95                  # POSIX exit: 0 OK, 1 warn, 2 crit, 3 no data
pulsarbar --watch --interval 60 --warn-at 80 --crit-at 95 \
  --on-warn /usr/local/bin/notify-warn \
  --on-reset /usr/local/bin/notify-reset \
  --webhook https://ntfy.sh/my-ai-alerts                     # add --once --json for single NDJSON pass
```

Ready-to-use configs live in [`packaging/claude-code/statusline.json`](packaging/claude-code/statusline.json), [`packaging/waybar/config.jsonc`](packaging/waybar/config.jsonc), [`packaging/sketchybar/pulsarbar.sh`](packaging/sketchybar/pulsarbar.sh), [`packaging/tmux/pulsarbar.conf`](packaging/tmux/pulsarbar.conf), [`packaging/starship/pulsarbar.toml`](packaging/starship/pulsarbar.toml), and [`packaging/mcp/pulsarbar-mcp.json`](packaging/mcp/pulsarbar-mcp.json).

### Built-In 8-Tool Read-Only MCP Server (`pulsarbar --mcp`)

Let **Claude Code, Cursor, Codex, or Antigravity** check which subscription has the most headroom right now over JSON-RPC 2.0 `stdio`—strictly read-only, bounded 256 KB line reader, zero emails/tokens/UUIDs, and opt-in repository/project folder names (`default: false`):

| MCP Tool | Purpose |
| :--- | :--- |
| `pulsarbar_usage_summary` | Live quota percentages, pace status, and reset countdowns (optional provider filter) |
| `pulsarbar_best_provider` | Rank connected subscriptions by highest remaining headroom (supports `exclude`) |
| `pulsarbar_history_overview` | 1–26 week peak pressure & AMP spend summary from the local archive |
| `pulsarbar_claude_code_stats` | 24h & 7d local `~/.claude/projects` sessions, tokens, cache hit % & API equivalent |
| `pulsarbar_local_agent_stats` | Combined Claude Code, Codex CLI, Gemini CLI & OpenCode stats (`includeRepos` opt-in) |
| `pulsarbar_agents_daily` | 1–30 day daily, model & opt-in per-project breakdown (`includeProjects` opt-in) |
| `pulsarbar_upcoming_resets` | Upcoming 5h/weekly quota resets, billing renewals & expiring manual reset vouchers |
| `pulsarbar_copilot_quota` | Read-only GitHub Copilot premium-request, chat & completion quota via local `gh` CLI |

```json
{
  "mcpServers": {
    "pulsarbar": {
      "command": "pulsarbar",
      "args": ["--mcp"]
    }
  }
}
```

---

## 05 / 26-Week Honest History, Zero-Cloud Sync & Privacy

- **Honest 26-Week Local Archive**: Samples every 15 minutes while running (always preserving quota drops and resets immediately). Weeks spent offline stay transparently blank—never fabricated as zero. Includes an interactive **8W / 12W / 26W Peak Intensity Heatmap**, 4-card KPI strips, clickable **intra-week burn curves**, **Upcoming Resets & Renewals** timeline with **`.ics`** export, **Weekly Markdown Digest**, formula-safe **CSV** / sanitized **JSON** export, and cross-platform **Import / Merge JSON**.
- **Zero-Cloud Multi-Machine Folder Sync**: Point PulsarBar at any iCloud Drive, Dropbox, Syncthing, or local shared directory to write compact `pulsarbar-<host>.json` files atomically (`O_NOFOLLOW`) and merge up to 32 peer machines cleanly off-thread—zero PulsarBar servers.
- **Defense-in-Depth Security**:
  - **Zero backend servers, zero analytics SDKs, zero prompt storage.**
  - **OS Keychain / Credential Manager / `libsecret`** for AMP & OpenRouter keys with explicit memory zeroization (`write_volatile` + fence in Rust; `memset_s` in Swift).
  - **`O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC` + owner UID / Windows ACL** checks on private files, exports (`0600`), and local scanners; `curl -q --proto =https --proto-redir =https` with absolute OS executable resolution; **zero-shell `execve`** validation on `--watch` hooks.
  - Strict WebView CSP (`script-src 'self'`, `base-uri 'none'`, `frame-ancestors 'none'`) and opt-in manual update checks verified against `SHA256SUMS`.

See [`SECURITY.md`](SECURITY.md) for the full threat model and vulnerability disclosure policy.

---

## 06 / Monorepo & Build from Source

| Directory | Stack | Output |
| :--- | :--- | :--- |
| [`apps/macos`](apps/macos) | Swift 6, SwiftUI, WidgetKit, AppIntents, Swift Charts, `SQLite3`, `SMAppService` | `dists/PULSARBAR-*-macos-arm64.dmg` |
| [`apps/desktop`](apps/desktop) | Rust, Tauri v2, vanilla ESM/CSS | `dists/` (Windows NSIS & portable ZIP, Ubuntu `.deb`, Omarchy `.pkg.tar.zst`, Linux ELF) |
| [`apps/desktop/provider-core`](apps/desktop/provider-core) | Shared Rust parsers, local scanners, Copilot client & hardened process runner | Linked by Desktop & CLI |
| [`apps/cli`](apps/cli) | Rust, Ratatui, Crossterm, Clap, Tokio | `dists/pulsarbar-*` (macOS universal, Linux `musl` x64 & ARM64, Windows x64) |
| [`apps/raycast`](apps/raycast) | TypeScript, React, `@raycast/api` v2.16+ Widgets | `dists/PULSARBAR-*-raycast.zip` |
| [`apps/vscode`](apps/vscode) | Zero-dependency JS VS Code / Cursor / Antigravity extension | `dists/PULSARBAR-*-vscode.vsix` |
| [`website`](website) | Astro + Cloudflare Workers | `website/dist/` |
| [`packaging`](packaging) | Homebrew, AUR, Winget, Claude Code, Waybar, SketchyBar, tmux, Starship, MCP | Ready-to-use configs & release manifest templates |

### Prerequisites
- **macOS app**: macOS 14+ with Xcode Command Line Tools (Swift 6).
- **Desktop, CLI, Raycast, VS Code & Website**: Rust 1.92+, Node.js 22+.
- **Cross-builds on Apple Silicon**:
  - Windows: `rustup target add x86_64-pc-windows-gnu`, `mingw-w64`, `nsis`
  - Linux CLI: `rustup target add x86_64-unknown-linux-musl aarch64-unknown-linux-musl`
  - Linux Desktop packages: Docker Desktop

### Make Targets

```bash
# Run all tests across macOS Swift, Desktop JS/packaging/Rust, CLI Rust, Raycast TS & VS Code JS
make test

# Run dependency security audits (npm audit + cargo audit)
make security-check

# Build ALL 12 platform artifacts & unified SHA256SUMS into root dists/
make build-all         # (alias: make dists)

# Or build individual targets into root dists/
make build-macos       # -> dists/PULSARBAR-*-macos-arm64.dmg (plus local dist/PULSARBAR.app)
make build-windows     # -> dists/PULSARBAR-*-windows-x64-setup.exe
make build-portable    # -> dists/PULSARBAR-*-windows-x64-portable.zip
make build-linux       # -> dists/PULSARBAR-*-ubuntu-amd64.deb, omarchy pkg.tar.zst & ai-bar-linux-x64
make package-cli       # -> dists/pulsarbar-{macos-universal,linux-x64,linux-arm64,windows-x64.exe}
make build-raycast     # -> dists/PULSARBAR-*-raycast.zip
make build-vscode      # -> dists/PULSARBAR-*-vscode.vsix

# Install CLI locally, check/build the website, or regenerate app icons
make install-cli
make web-check && make web-build
make icons
```

---

## Documentation, Community & License

- **Flight Manual Docs**: [pulsarbar.dev/docs](https://pulsarbar.dev/docs/)
- **Full Changelog**: [`CHANGELOG.md`](CHANGELOG.md) · [pulsarbar.dev/changelog](https://pulsarbar.dev/changelog/)
- **Contributing**: [`CONTRIBUTING.md`](CONTRIBUTING.md) · [`CODE_OF_CONDUCT.md`](CODE_OF_CONDUCT.md)
- **Security Policy**: [`SECURITY.md`](SECURITY.md)
- **Download Checksums**: [GitHub Releases (`SHA256SUMS`)](https://github.com/taylormaguire/pulsarbar/releases/latest/download/SHA256SUMS)
- **License**: [MIT](LICENSE)
