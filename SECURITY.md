# Security Policy

## Architecture & Trust Model

PULSARBAR is designed from the ground up as a **local-first, read-only, zero-telemetry** suite across macOS, Windows, Linux, Terminal/CLI/MCP, and Raycast:

- **Zero backend servers or analytics**: Quota checks go directly from your machine to your AI providers over TLS. There are no PulsarBar cloud services, proxies, or analytics SDKs.
- **Strictly read-only**: PULSARBAR reads usage endpoints, local CLI outputs, and local coding-agent transcripts without sending prompts, consuming model tokens, or mutating provider accounts.
- **OS-native credential isolation & zeroization**:
  - **AMP Code** secondary tokens and optional **OpenRouter** API keys are stored exclusively in **macOS Keychain**, **Windows Credential Manager**, or **Linux `libsecret`** (never written to plaintext JSON or history archives). Key buffers and temporary child-environment copies are explicitly zeroized in memory (`write_volatile` + compiler fence in Rust; `memset_s` in Swift).
  - **Claude** and **Grok** sessions run inside isolated per-account WebView storage partitions restricted to strict provider & SSO origin allowlists (restricting `www.google.com` subframes strictly to `/recaptcha/`), blocking downloads and popups, and using per-session random nonces for identity lookup.
  - **Codex** and **Antigravity (Gemini)** secondary accounts use isolated per-account profile directories with owner-only permissions (`0700` / `0600`) and Windows ACL verification.
- **Hardened local file, scanner, export & process handling**:
  - Local storage and export writes use atomic create-temp (`0600`) → `fsync` → rename, rejecting symlinks (`O_NOFOLLOW` / `FILE_FLAG_OPEN_REPARSE_POINT`), FIFOs (`O_NONBLOCK`), non-regular files, and unexpected owners/link counts.
  - Local coding-agent scanners (`~/.claude/projects`, `~/.codex/sessions`, `~/.gemini/tmp`, and OpenCode legacy JSON + read-only v2 SQLite `~/.local/share/opencode/opencode.db`) stream line-by-line, head+tail, or read-only SQLite queries (`SQLITE_OPEN_READONLY` / `sqlite3 -readonly -json` with WAL-aware cache & 512 MiB file ceiling) with owner UID checks, symlink skipping, depth limits, and saturating integer arithmetic — never retaining conversation text.
  - Opt-in `pulsarbar --copilot` (and MCP `pulsarbar_copilot_quota`) invokes the user's local signed-in `gh` CLI (`gh api /copilot_internal/user`) via resolved trusted binary paths without reading or storing GitHub tokens in PULSARBAR.
  - Opt-in `pulsarbar --watch` local hook executables (`--on-warn`, `--on-crit`, `--on-reset`) are invoked directly with `execve` (never via `/bin/sh`) after validating an absolute path with no `..`, regular non-symlink file type, owner/root UID, execute bit, and non-group/world-writable permissions, running inside a cleared environment containing only safe `PATH` and `PULSARBAR_*` fields. Opt-in `--webhook` rejects non-HTTPS URLs, embedded credentials, and control characters, and sends sanitized JSON (zero emails or tokens) via `curl -q --proto =https --proto-redir =https --max-redirs 0`.
  - Child CLI execution validates executable ownership, ancestor directories, and permissions (rejecting group/world-writable binaries and untrusted symlink targets), runs with a minimal sanitized `PATH`/environment, passes `-q` as the first argument to OS system `curl` (blocking `~/.curlrc` / `_curlrc` hijacking), passes credentials only via stdin `--config -`, and never invokes a shell.
  - CSV exports neutralize spreadsheet formula prefixes (`=`, `+`, `-`, `@`, `\t`, `\r`); `.ics` exports sanitize UIDs to strict ASCII without exposing account UUIDs; Markdown digests escape table delimiters and omit private repository folder names by default; SketchyBar output strips shell metacharacters (`$`, `` ` ``, quotes, newlines).
  - The Raycast extension reveals local repository folders via `showInFinder` after rejecting UNC paths and executable bundle extensions (`.app`, `.pkg`, `.command`, etc.), and stores its file-stat cache inside a private `0700` user cache directory rather than shared `/tmp`.
  - The macOS WidgetKit extension reads only a zero-PII `widget-snapshot.json` inside its own sandboxed container.
- **Strictly bounded read-only MCP server**:
  - `pulsarbar --mcp` exposes 8 strictly read-only JSON-RPC tools over `stdio` with a bounded 256 KB line reader (preventing OOM DoS from unbounded stdin), never returns emails/tokens/account UUIDs, and omits local repository folder names unless explicitly opted in.
- **Strict WebView & Web CSP**:
  - The Tauri dashboard restricts IPC commands strictly to the bundled `main` window via `permissions/dashboard.toml` and `main_only(&window)?` checks, with `script-src 'self'`, `base-uri 'none'`, `frame-src 'none'`, `object-src 'none'`, and `form-action 'none'`.
  - Release metadata verification (both website `/api/releases` and opt-in manual update checks) requires HTTPS-only requests with redirects disabled, compile-time configured GitHub owner in release builds, non-draft/non-prerelease tags, exact tag URLs, and a verified 64-hex `SHA256SUMS` asset digest.

## Supported Versions

Security fixes are applied to the latest `0.6.x` release line on `main`.

## Reporting a Vulnerability

Please do **not** open a public GitHub issue for security vulnerabilities.

Instead, report vulnerabilities privately via GitHub Security Advisories (**Security → Advisories → Report a vulnerability**) on this repository. Include:

1. Affected component (`apps/macos`, `apps/desktop`, `apps/cli`, `apps/raycast`, `apps/desktop/provider-core`, or `website`)
2. Reproduction steps or proof of concept
3. Impact assessment and any suggested remediation

We aim to acknowledge reports within 48 hours and coordinate a verified patch before public disclosure.
