# Changelog

All notable changes to PULSARBAR are documented in this file.

## [0.6.2] - 2026-12-23

### Fixed
- **Microsoft Entra ID Device Auth & Conditional Access SSO**: Allowed `device.login.microsoftonline.com`, `certauth.login.microsoftonline.com`, `sts.windows.net`, `autologon.microsoftazuread-sso.com`, `enterpriseregistration.windows.net`, and Microsoft Entra sovereign cloud login hosts (`login.microsoftonline.us`, `login-us.microsoftonline.com`, `login.partner.microsoftonline.cn`, `login.chinacloudapi.cn`) across both macOS and Windows/Linux.
- **macOS Conditional Access Client Certificate Support**: Added HTTPS/443 client-certificate challenge forwarding in `ClaudeConnection` strictly for `device.login.microsoftonline.com` and `certauth.login.microsoftonline.com`, matching only the server's requested CA issuers (`kSecMatchIssuers`) against macOS Keychain identities.

## [0.6.1] - 2026-12-23

### Fixed
- **Claude Enterprise / M365 SSO Sign-In**: Allowed Claude's WorkOS enterprise SSO hosts (`sso.claude.com`, `api.workos.com`, `auth.workos.com`) and Microsoft Entra / M365 sign-in endpoints (`login.microsoft.com`, `login.live.com`, `login.windows.net`), plus `account.apple.com` parity on desktop, across both macOS (`ProviderSecurity.swift`) and Windows/Linux (`backend.rs`) while keeping strict cross-provider isolation and locking usage/billing extraction exclusively to `https://claude.ai`.
- **macOS Connect Claude Redirect & Diagnostics**: Automatically redirects from `https://claude.ai/new` to `/settings/usage` after completing sign-in (matching desktop), and displays the blocked hostname in the Connect Claude status bar if a custom enterprise IdP redirect is blocked.
- **Website & Dependencies**: Updated Tauri/Rust/Raycast dependencies and fixed Cloudflare Worker redirect handling and Raycast TypeScript 7 types.

## [0.6.0] - 2026-12-12

### Added
- **Codex CLI Local Telemetry & Per-Project / Repo Attribution**:
  - Fast O(1)-RAM head+tail `lseek` scanner for `~/.codex/sessions/**/*.jsonl` (symlink-safe via `O_NOFOLLOW`, `(mtime, size)`-cached, handles multi-hundred-MB rollout files in `<1ms`) alongside `~/.claude/projects/**/*.jsonl`.
  - Automatic per-repository/project attribution (`topRepos7d`) aggregated across Claude Code + Codex CLI sessions, surfaced in macOS, Desktop, CLI TUI (`Usage`, `Insights`, `--once`, `--json`), and MCP.
- **Native macOS Desktop & Notification Center Widgets (WidgetKit)**:
  - Sandboxed `PULSARBARWidget.appex` embedded in `PULSARBAR.app/Contents/PlugIns/` providing native **Small, Medium & Large** macOS Notification Center / Desktop widgets with live `Text(resetsAt, style: .relative)` countdowns, Most Headroom summary, and combined Local Agents (Claude Code + Codex CLI) 24h telemetry backed by a zero-PII live snapshot (`widget-snapshot.json`).
- **Expanded Local Coding Agent Telemetry (Claude Code, Codex CLI, Gemini CLI & OpenCode + v2 SQLite)**:
  - Added zero-dependency, `O_NOFOLLOW | O_NONBLOCK`, owner-checked, `(mtime, size)`-cached scanners for **Gemini CLI** (`~/.gemini/tmp/*/chats/session-*.json[l]`) and **OpenCode** (both legacy `~/.local/share/opencode/storage/message/**/*.json` and v2 read-only SQLite `~/.local/share/opencode/opencode.db` via native `SQLite3` in Swift `UsageCore` and WAL-aware read-only `sqlite3 -readonly -json` in Rust `provider-core`), unifying all 4 agents in summaries, per-repo rankings, and 30-day `--agents` analytics.
  - Ported Gemini CLI and OpenCode local scanners to `apps/raycast`, giving the Raycast **Local Coding Agents** widget full 4-agent parity across macOS & Windows.
- **Read-Only GitHub Copilot Quota (`--copilot` & 8th MCP Tool) and `--watch` Threshold Hooks**:
  - Added `pulsarbar --copilot` (`--json`) and the 8th strictly read-only MCP tool `pulsarbar_copilot_quota`, querying `/copilot_internal/user` via the user's already-signed-in local `gh` CLI with zero tokens stored in PULSARBAR.
  - Added `pulsarbar --watch` (`--interval`, `--once`, `--json`, `--on-warn`, `--on-crit`, `--on-reset`, `--webhook`) with reset-cycle deduplication, direct zero-shell local executable validation & invocation (absolute non-symlink, owner-owned, non-group/world-writable, clean env), and HTTPS-only `--webhook` delivery (`curl -q --proto =https --proto-redir =https --max-redirs 0`).
- **Dual-Bar macOS Menu Bar Glyph, Apple Shortcuts (`AppIntents`), `pulsarbar://` URLs & Monthly Budgets**:
  - Added **Dual bars (5h + 7d)** menu bar mode on macOS rendering stacked template bars for burst + weekly windows at a glance.
  - Added native macOS **App Intents** (`Get Most AI Headroom`, `Get AI Usage Summary`, `Toggle Floating HUD`, `Refresh Usage`) and strictly allowlisted `pulsarbar://` deep links (`open`, `dashboard`, `hud`, `history`, `refresh`).
  - Added optional **Monthly AI Budget Cap** and **Display Currency** (`USD`, `EUR`, `GBP`, `CAD`, `AUD`, `JPY`) across macOS & Desktop History.
- **Interactive TUI Agents & Resets Tabs, Prometheus Metrics, On-Demand `--status` & Zero-Dependency VS Code Extension**:
  - Added interactive `4 Agents` and `5 Resets` pages to the Ratatui TUI (cosmic & compact modes), `--format prometheus` OpenMetrics exporter, and strictly on-demand `--status` provider incident checker over HTTPS (`curl -q --proto =https`, 256 KB cap).
  - Added zero-dependency, zero-network **VS Code / Cursor / Windsurf / Antigravity** status-bar extension (`apps/vscode/`) reading local snapshots with `O_NOFOLLOW` + UID guards.
  - Added static Linux ARM64 CLI (`pulsarbar-linux-arm64`), fixed Homebrew Cask DMG URL, and added GitHub SLSA Build Provenance attestations (`actions/attest-build-provenance@v2`) in release CI.
- **Claude Code `statusLine` Integration, `--agents` Breakdown, `--resets` / `--ics` & 8-Tool MCP Server**:
  - Added `pulsarbar --format claude-statusline` (merging piped Claude Code JSON stdin with live Claude 5h/7d quotas and reset countdowns in `<5 ms` via compact `latest-snapshot.json`) plus drop-in config [`packaging/claude-code/statusline.json`](packaging/claude-code/statusline.json).
  - Added `pulsarbar --agents daily|projects|models --days 1..30` (plain text & `--json`) for 30-day local Claude Code + Codex CLI + Gemini CLI + OpenCode cost/token/cache breakdowns, `pulsarbar --resets`, and `pulsarbar --ics` RFC 5545 calendar export.
  - Expanded the strictly read-only stdio MCP server to 8 tools (`pulsarbar_agents_daily`, `pulsarbar_copilot_quota`, `pulsarbar_local_agent_stats`, `pulsarbar_upcoming_resets`, `pulsarbar_claude_code_stats`, `pulsarbar_history_overview`, `pulsarbar_best_provider`, `pulsarbar_usage_summary`) with opt-in `includeRepos`/`includeProjects` privacy controls (`default: false`).
- **Raycast v2.16+ Root Search Widgets Extension (`apps/raycast`)**:
  - 4 native Raycast Root Search widgets powered by `@raycast/api` v2.16+: **AI Usage Limits** (`Widget.Gauges`, Ring & Dial modes with provider icons and Gemini/AGY split), **Quota Burn Trends** (`Widget.Charts` with honest `null` offline gaps and `80%` threshold), **Local Coding Agents** (`Widget.Stats` for Claude Code + Codex CLI + top repo), and **Resets & Most Headroom** (`Widget.List`), plus **AI Usage Dashboard** and **Copy Weekly Digest** commands (macOS & Windows, zero network, `O_NOFOLLOW` local file reads).
- **Upcoming Resets & Renewals Timeline, RFC 5545 `.ics` Export & Most Headroom Ranker**:
  - Chronological **Upcoming resets & renewals** timeline on History (`macOS`, `Desktop`, `CLI`, and MCP `pulsarbar_upcoming_resets`) combining quota resets, billing renewals, and expiring manual reset vouchers.
  - One-click **Export Resets & Renewals (.ics)** generating standards-compliant RFC 5545 calendars with sanitized ASCII UIDs and 24h `VALARM` reminders for renewals and expiring vouchers.
  - Human-facing **Most Headroom** recommendation pill across macOS & Desktop (treating Gemini models and Antigravity 3P partner buckets independently) plus `pulsarbar --best` (`--best --json`) in the CLI.
- **Notification Quiet Hours, Per-Account Snooze, Weekly Markdown Digest, Codex Local Card & Zero-Cloud Folder Sync**:
  - Configurable **Quiet hours** (with midnight wrap-around) and right-click **"Snooze alerts until reset"** per account across macOS & Desktop.
  - **Copy Weekly Digest (Markdown)** on History and `pulsarbar --digest` in the CLI for share-safe standup/team recaps (omitting private repo names, emails, and account IDs).
  - Added local **Codex CLI Sessions** telemetry card to the Desktop Codex History view and live 5s relative status-age ticking.
  - **Zero-Cloud Multi-Machine Auto-Sync Folder**: point PULSARBAR at any iCloud Drive, Dropbox, Syncthing, or local shared directory to automatically write compact `pulsarbar-<host>.json` atomically (`O_NOFOLLOW`) and merge up to 32 peer machine snapshots cleanly off-thread.

### Performance
- **Streaming O(1)-RAM Local Agent Scanners (Rust `provider-core`, Swift `UsageCore`, Raycast TS)**: Replaced whole-file reads with streaming 64 KB chunk/line parsing for `~/.claude/projects/**/*.jsonl` (handling 150 MB+ files and >256 KB lines cleanly), `YYYY/MM/DD` directory date pruning and reverse tail scans for `~/.codex/sessions`, and concurrent `async let` / `tokio::join!` refresh pipelines.
- **Sub-5ms Status-Bar & Widget Snapshots**: Desktop writes a compact diff-gated `latest-snapshot.json` consumed by CLI status-bar presets (`claude-statusline`, `waybar`, `sketchybar`, `tmux`, `starship`, `--best`, `--check`, `--resets`) and Raycast widgets without parsing multi-MB 26-week history archives; macOS diff-gates `WidgetCenter.shared.reloadAllTimelines()`.
- **UI, IPC & Website Responsiveness**: Cached `MetaCache` (`recorded_accounts`, `earliest`, `history_overview`), `launch_at_login`, and off-Mutex folder sync in Tauri; cached `DeckRow` & static nebula textures in Ratatui; cached `cachedIntraWeekSeries` in Swift; converted TUI web screenshots to WebP (55% smaller), throttled `OrbitalCanvas` to 30 FPS / 1.5x DPR with deep-scroll pause, and rAF-coalesced simulator sliders.

### Security
- **Cross-App Defense in Depth**: Added `curl -q` and absolute system executable resolution (`system_executable`), `O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC` + UID/reparse-point checks across all local file readers, Windows ACL validation on private directories, `memset_s` / `ZeroizingEnv` secret zeroization, per-window random IPC nonces in Desktop WebView scripts, download blocking in macOS WKWebViews, `O_CREAT | O_EXCL` `0600` exports, CSV spreadsheet formula neutralization (`=+-@\t\r`), strict ASCII ICS UIDs & CRLF stripping, full ANSI CSI/OSC stripping in CLI, bounded MCP stdin lines (256 KB), private `0700` Raycast scanner cache, `showInFinder` path-safety checks (blocking UNC & `.app` bundles), HSTS `includeSubDomains` + multi-pass `decodeURIComponent` middleware on the website, and HTTPS RFC 3161 signing timestamps + release tag/signing verification in CI.

### Fixed
- **Cross-Platform History Import & Codex Token Accounting**: Fixed macOS `UsageHistoryStore.decodeImport` to accept Desktop fractional ISO-8601 timestamps and `"used"`/`"cost"`/`"orbHours"` fields; fixed Raycast Codex scanner double-counting `reasoning_output_tokens` and unified Codex model pricing across Swift, Rust, and TypeScript; excluded Gemini 3P partner buckets from menu bar / tray highest-pressure labels; fixed double provider prefix in `pulsarbar --check` and AMP violet color in WidgetKit.
- **macOS Floating Desktop Widget HUD**: Restored smooth window dragging via `NSEvent.mouseLocation`, fixed the expand button via an explicit `AppDelegate.openMainDashboard()` hook with `20×20` hit targets, and fixed Gemini/Antigravity HUD percentage display so Gemini models are not shadowed by exhausted Claude/GPT partner buckets.
- **Claude Code Local Telemetry Pricing & Formatting**: Updated Opus 4.5+/5.x API equivalent pricing (`$5/$25` per 1M tokens) and added `B` token formatting for billion-token windows.

## [0.5.0] - 2026-12-12

### Added
- **Glanceable Menu Bar Readouts, Global Hotkeys & Floating Desktop Widget HUD**:
  - Customizable macOS menu bar readout modes (*Icon only*, *Highest pressure %*, *Pinned provider %*) respecting `% used` / `% left`.
  - Global macOS keyboard shortcuts (`⌥⌘P` dashboard toggle, `⌥⌘W` Floating Desktop Widget HUD) via Carbon `RegisterEventHotKey` (zero Accessibility permissions required).
  - Compact translucent **Floating Desktop Widget HUD** on macOS (always-on-top toggle, persisted screen position, live mini meters + Claude Code 24h pulse) and **Always-on-top Pin mode** on Desktop (Windows/Linux).
- **Opt-In Local OS Notifications (macOS, Linux & Windows)**:
  - Deduplicated per quota reset cycle: fires on configurable usage warning threshold (`50%–95%`), 100% limit reached, **depleted limit reset**, and expiring manual resets / cloud credits (`<= 48h`).
- **Claude Code Local Telemetry & OpenRouter API Credit Watch**:
  - Fast, symlink-safe, `(mtime, size)`-cached local scanner for `~/.claude/projects/**/*.jsonl` (with streaming `message.id` deduplication) surfacing 24h & 7d sessions, total tokens, cache hit rate, top models, and est. API equivalent across macOS, Desktop, and CLI — zero network and zero conversation retention.
  - Opt-in **OpenRouter API Credit Watch** stored strictly in OS Keychain / Credential Manager / `libsecret` (delivered over stdin `--config -` on Rust with volatile buffer zeroization, never on argv).
- **Plan Right-Sizing ROI, Burn Rhythm & Cross-Platform Archive Import/Merge**:
  - History **Plan right-sizing** signals (*Frequently bottlenecked*, *Likely over-provisioned*, *Well-sized*) and **Burn rhythm** day-of-week & time-of-day activity bars computed strictly from observed positive 15-minute deltas.
  - **Import / Merge JSON** across macOS and Desktop supporting native macOS archives, Desktop ISO-8601 archives, and sanitized exports with deduplication and symlink rejection.
- **CLI Prompt Presets, POSIX Threshold Checks & Read-Only MCP Server**:
  - `--format tmux`, `--format starship`, `--format prompt` plus drop-in configs in `packaging/{tmux,starship,mcp}/`.
  - `--check --warn-at <pct> --crit-at <pct>` returning POSIX exit codes (`0` OK, `1` warning, `2` critical, `3` no data).
  - `pulsarbar --mcp`: strictly read-only JSON-RPC 2.0 Model Context Protocol server over stdio exposing `pulsarbar_usage_summary`, `pulsarbar_best_provider`, `pulsarbar_history_overview`, and `pulsarbar_claude_code_stats`.

### Fixed
- **macOS ChatGPT / Codex Loading**: Replaced Foundation `FileHandle.read(upToCount: 65_536)` (which blocked until 64 KB or EOF on persistent bidirectional pipes) with POSIX `Darwin.read` in `CodexClient.swift` and `UsageCommandRunner.swift`.

## [0.4.0] - 2026-12-12

### Added
- **History Overhaul (macOS, Desktop & CLI)**:
  - Cross-provider **All** overview tab featuring an interactive **Peak Intensity Heatmap** (`8W` / `12W` / `26W`) with honest blank slots for offline weeks and click-to-drill-in navigation.
  - 4-card **KPI summary strips** across every provider view (Week-over-Week delta, period average, period peak / 100% limit hits, ≥90% pressure weeks & detected reset drops, plus AMP period totals, weekly avg, tokens, and Orb hours).
  - **Intra-week 15-minute burn & reset curve** drill-down (Swift Charts on macOS; inline SVG on Desktop) with reset-drop markers and week-to-week stepping.
  - Sanitized **Export CSV** / **Export JSON** and **Reveal Archive** controls plus local archive stats (`snapshots · size · earliest date`).
  - Optional per-account **monthly subscription cost** input rolled up with AMP weekly run-rate into **Est. monthly spend** on the History overview.
  - CLI `--weeks <1..26>`, interactive `w` key range cycling (`8W → 12W → 26W`), terminal peak intensity heatmap card, and AMP Orb hours.
- **Status-Bar Integration Presets (`pulsarbar` CLI)**:
  - `--format waybar` emitting Waybar custom module JSON (`text`, `alt`, `tooltip`, `class`, `percentage`).
  - `--format sketchybar` emitting single-line sanitized `key=value` output for SketchyBar.
- **Launch at Login & Manual Verified Update Check**:
  - Native `SMAppService.mainApp` Launch at Login toggle on macOS and cross-platform autostart (Linux XDG `.desktop`, Windows `HKCU\...\Run`, macOS LaunchAgent) on Desktop.
  - Strictly opt-in manual **Check for updates** verifying HTTPS GitHub Release metadata and `SHA256SUMS` digests (zero background network calls).
- **Desktop UX & Accessibility**:
  - Refresh spinner feedback (`state.refreshing`), keyboard shortcuts (`Ctrl/⌘+R`, `1`/`2`/`3`, `u`), and full ARIA menu/dialog keyboard navigation.

### Performance
- **Tauri Backend**: Stripped the raw multi-MB 26-week `history` array from `snapshot()` IPC payloads in favor of Rust-aggregated `history_overview` and `history_detail` commands; wrapped atomic writes in 64 KB `BufWriter`; debounced off-lock `spawn_blocking` history flushes with synchronous flush on exit; cached Linux Omarchy palette reads by `(mtime, len)`.
- **macOS App**: Added async startup history loading, debounced background serial-queue disk persistence (with synchronous flush on termination), revision-keyed in-memory History view caches, O(1) monotonic appends, and decoupled 30s timer ticks from `@Published var now`.
- **Rust CLI**: Added `(mtime, len)` file-fingerprint caching on idle 30s reloads, cached deep-space background and reusable `BrailleCanvas`, and coalesced queued keyboard events.
- **Website**: Added in-flight request coalescing and canonical cache keys on `/api/releases`, lazy-loaded TUI screenshots, immutable `/_astro/*` headers, rAF-throttled scroll/canvas listeners, and WCAG AA contrast improvements.

### Security
- Hardened Windows ACL validation (`windows_trusted_acl`), symlink/reparse-point checks, and Unix `O_NOFOLLOW` + `fstat`/`fchmod` enforcement across `provider-core`, `src-tauri`, `cli`, and macOS `PrivateFile`.
- Zeroized `AMP_API_KEY` buffers in memory, bounded child pipe reads (4 MB cap) with `SIGTERM → SIGKILL` escalation, dropped Docker build container capabilities, tightened Desktop CSP (`style-src 'self'; style-src-attr 'unsafe-inline'`), and hardened Astro middleware path normalization.
