## Summary

<!-- Briefly explain what this PR changes and why. Link any related issue (`Closes #123`). -->

## Affected Surfaces

- [ ] macOS (`apps/macos`)
- [ ] Windows / Linux Desktop (`apps/desktop`)
- [ ] Shared Rust Provider Core (`apps/desktop/provider-core`)
- [ ] Terminal TUI / CLI / MCP (`apps/cli`)
- [ ] Raycast Extension (`apps/raycast`)
- [ ] VS Code / Cursor Extension (`apps/vscode`)
- [ ] Website / Docs (`website/`, `README.md`, `CHANGELOG.md`)
- [ ] Packaging / CI (`packaging/`, `.github/`)

## Verification

- [ ] Ran relevant local test suites (`make test`, `make web-check`, `cargo clippy --locked --all-targets -- -D warnings`)
- [ ] Added or updated unit tests covering the change

## Security & Privacy Checklist

- [ ] Preserves PULSARBAR's **zero-telemetry** and **strictly read-only** guarantees
- [ ] No credentials, emails, tokens, or account UUIDs leaked to logs, exports, snapshots, or MCP responses
- [ ] Local file access rejects symlinks/reparse points (`O_NOFOLLOW` / `FILE_FLAG_OPEN_REPARSE_POINT`) and validates ownership/bounds
- [ ] Subprocess execution avoids shell expansion and validates executable trust
