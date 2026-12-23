# PulsarBar Website (Astro + Cloudflare Workers)

Marketing and open-source release hub for **PulsarBar** (formerly AI Bar), built with Astro 7 and deployed to Cloudflare Workers via `@astrojs/cloudflare`.

This folder contains only the website. Application source lives in `apps/macos/`, `apps/desktop/`, and `apps/cli/` at the repository root. Run `make help` from the root for build and test commands.

## Configure Your GitHub Repository

Set `SITE_CONFIG.github.owner` and `SITE_CONFIG.github.repo` in `src/config/site.ts` to a public repository you control, then rebuild. The owner is intentionally empty until confirmed. Without a configured repository, the site disables downloads and source links.

The Worker can also take `GITHUB_OWNER` and `GITHUB_REPO` at runtime for release lookup. Keep both consistent with the static site configuration. The public API needs no GitHub token. An unavailable API or missing checksum leaves downloads disabled.

## Development & Deployment

```bash
cd website
npm ci
npm test         # Exercise release integrity and failure paths
npm run dev      # Astro + workerd local dev server
npm run check    # TypeScript & Astro diagnostics
npm run build    # Build static assets + Cloudflare Worker bundle
npm run preview  # Run production bundle in Wrangler locally
npm run deploy   # Build and deploy to Cloudflare Workers
```

## Release Artifacts Auto-Matched by `/api/releases`

Publish a stable `vMAJOR.MINOR.PATCH` GitHub Release with a single `SHA256SUMS` file. Each line should contain a SHA-256 digest, two spaces, and the exact filename. Use a plain filename without directories. The Worker accepts the following assets, with `VERSION` matching the tag without its leading `v`.

- `PULSARBAR-VERSION-macos-arm64.dmg`
- `PULSARBAR-VERSION-windows-x64-setup.exe`
- `PULSARBAR-VERSION-windows-x64-portable.zip`
- `PULSARBAR-VERSION-ubuntu-amd64.deb`
- `PULSARBAR-VERSION-omarchy-x86_64.pkg.tar.zst`
- `ai-bar-linux-x64`
- `pulsarbar-macos-universal`
- `pulsarbar-linux-x64`
- `pulsarbar-windows-x64.exe`

The Worker checks the downloaded manifest against its GitHub asset digest and lists only files whose manifest entry matches GitHub’s SHA-256 digest. This detects incomplete releases and stale checksums. Publisher authentication still depends on the repository and code signing.
