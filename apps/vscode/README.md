# PULSARBAR for VS Code, Cursor, Windsurf & Antigravity

Zero-dependency, zero-network status bar extension that displays live AI quota percentages, Most Headroom recommendations, and 24h local coding agent activity directly in your editor status bar.

## Security & Performance
- **Zero network calls** and **zero runtime npm dependencies**.
- Reads local `latest-snapshot.json` / `widget-snapshot.json` (~1–2 KB) via `O_NOFOLLOW | O_NONBLOCK`, owner UID verification, and a 256 KB cap.
- Hover tooltips sanitize control characters and Markdown metacharacters (`md.isTrusted = false`).

## Test & Run Locally

```bash
# Run unit tests
make test-vscode

# Launch in VS Code / Cursor Extension Development Host
code --extensionDevelopmentPath="$PWD/apps/vscode"
```
