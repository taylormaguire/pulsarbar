# Contributing to PULSARBAR

Thank you for your interest in contributing to **PULSARBAR**!

## Core Design Principles

Before opening a pull request, please keep PULSARBAR's non-negotiable guarantees in mind:

1. **Zero telemetry & local-first**: No analytics SDKs, no cloud relay servers, no background network calls to non-provider hosts.
2. **Strictly read-only**: Provider adapters, local agent scanners, CLI flags, and MCP tools must never send prompts, consume tokens, or mutate user accounts.
3. **Defense-in-depth security**:
   - Store secrets strictly in OS-native vaults (macOS Keychain, Windows Credential Manager, Linux `libsecret`) and zeroize secret buffers in memory after use.
   - Open local files with symlink/FIFO protection (`O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC` / `FILE_FLAG_OPEN_REPARSE_POINT`), owner UID / ACL checks, and explicit size limits.
   - Never invoke external tools through `/bin/sh` or `cmd.exe`; resolve system executables from trusted OS directories and pass `-q` as the first argument to `curl`.
   - Keep exports (`.csv`, `.json`, `.ics`, Markdown digests) and MCP tool payloads free of account UUIDs, emails, tokens, and injection payloads.
4. **Honest data**: Never fabricate zero readings for offline periods or guess unreported quotas.

## Repository Structure

| Directory | Stack | Test Command |
| :--- | :--- | :--- |
| `apps/macos` | Swift 6, SwiftUI, WidgetKit, AppIntents | `make test-macos` |
| `apps/desktop` | Rust + Tauri v2, vanilla ESM/CSS | `make test-desktop` |
| `apps/desktop/provider-core` | Shared Rust provider parsers & local scanners | `cargo test --manifest-path apps/desktop/provider-core/Cargo.toml` |
| `apps/cli` | Rust + Ratatui TUI, CLI, `--watch`, MCP server | `make test-cli` |
| `apps/raycast` | TypeScript + `@raycast/api` v2.16+ Widgets | `make test-raycast` |
| `apps/vscode` | Zero-dependency JS VS Code / Cursor extension | `make test-vscode` |
| `website` | Astro + Cloudflare Workers | `make web-check && make web-build` |

## Local Development Workflow

```bash
# Run every test suite on macOS (or run individual make test-* targets on Linux/Windows)
make test

# Check Rust lints (CI enforces -D warnings on macOS, Linux, and Windows)
cargo clippy --locked --all-targets --manifest-path apps/cli/Cargo.toml -- -D warnings
cargo clippy --locked --all-targets --manifest-path apps/desktop/src-tauri/Cargo.toml -- -D warnings

# Run dependency audits
make security-check

# Verify website tests, Astro typecheck, and production build
make web-check && make web-build
```

> **Note:** When running standalone `cargo test` inside `apps/desktop/provider-core`, remove any generated `apps/desktop/provider-core/Cargo.lock` before committing—the crate's lockfiles live in `apps/cli/Cargo.lock` and `apps/desktop/src-tauri/Cargo.lock`.

## Submitting a Pull Request

1. Fork the repository and create a focused feature or fix branch off `main`.
2. Add or update tests covering your change.
3. Keep PRs focused and well-scoped; update `CHANGELOG.md` and docs (`README.md`, `website/src/pages/docs.astro`) when adding user-visible features.
4. Complete the pull request checklist and make sure all GitHub Actions CI checks pass.

## Security Issues

Do **not** open a public issue or PR for security vulnerabilities. Report them privately via [GitHub Security Advisories](https://github.com/taylormaguire/pulsarbar/security/advisories/new) as described in [SECURITY.md](SECURITY.md).
