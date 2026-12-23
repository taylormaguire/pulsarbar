# PULSARBAR for Raycast (Widgets & Commands)

Native **Raycast v2.16+ Root Search Widgets** and companion commands powered by your local PULSARBAR telemetry — **zero network calls, zero credentials read, macOS & Windows**.

## Included Widgets (`Manage Widgets` in Raycast)

1. **AI Usage Limits** (`Widget.Gauges`, refreshes every `5m`)
   - Radial rings (with light/dark-adaptive provider icons) or precision tick dials for **Claude**, **ChatGPT / Codex**, **Gemini**, **AGY · Claude/GPT** (kept strictly separate), **Grok**, and **AMP Code**.
   - Configurable `% Used` / `% Remaining`, **Ring vs Dial** style, and **Pressure vs Provider Brand** colors.
2. **Quota Burn Trends** (`Widget.Charts`, refreshes every `15m`)
   - Time-placed 7-day or 24-hour quota burn curves per provider straight from `usage-history.json`, preserving honest `null` offline gaps and an `80%` dashed warning threshold.
3. **Local Coding Agents** (`Widget.Stats`, refreshes every `5m`)
   - Rolling 7-day or 24-hour **Claude Code** (`~/.claude/projects/**/*.jsonl`) + **Codex CLI** (`~/.codex/sessions/**/*.jsonl`) token volume, cache hit ring, session count, est. API equivalent, and top active repository.
4. **Resets & Most Headroom** (`Widget.List`, refreshes every `5m`)
   - Pins the **Most Headroom** provider recommendation at the top, followed by chronological upcoming quota resets and expiring manual reset vouchers (`Rows` or `Tiles` layout).

## Companion Commands

- **AI Usage Dashboard** (`dashboard`): Searchable full breakdown of all providers, limits, credits, local coding agents, top repositories, and upcoming resets with quick actions (`⌘U` toggle used/left, `⌘⇧D` copy Weekly Markdown Digest, copy `.ics` calendar, launch PULSARBAR).
- **Copy Weekly Digest** (`copy-weekly-digest`): One-shot command that copies the share-safe PULSARBAR Weekly Markdown Digest to your clipboard.

## Local Setup

```bash
# Install dependencies & verify unit tests
npm install --prefix apps/raycast
npm test --prefix apps/raycast

# Build & install directly into Raycast (~/.config/raycast/extensions/pulsarbar)
npm run build --prefix apps/raycast

# Or run live development mode to auto-register with Raycast
npm run dev --prefix apps/raycast
```

Then open Raycast:
1. If not already listed, run **Import Extension** and select `apps/raycast` (or run `npm run dev` once).
2. Run **Manage Widgets** in Raycast Root Search and add any of the 4 PULSARBAR widgets.

## Privacy & Security

- Reads only local PULSARBAR files (`usage-history.json` / macOS `widget-snapshot.json`) and local JSONL coding-agent logs using `O_NOFOLLOW` + regular-file/owner/size bounds.
- Zero network requests, zero Keychain/token access, and never includes account IDs or emails in copied digests.
