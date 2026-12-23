/// <reference types="@raycast/api">

/* 🚧 🚧 🚧
 * This file is auto-generated from the extension's manifest.
 * Do not modify manually. Instead, update the `package.json` file.
 * 🚧 🚧 🚧 */

/* eslint-disable @typescript-eslint/ban-types */

type ExtensionPreferences = {
  /** Quota Display Mode - Show quota percentages as % used or % remaining. */
  "displayMode": "used" | "remaining",
  /** Custom History File (Optional) - Override the auto-detected PULSARBAR usage-history.json path. */
  "historyPath"?: string
}

/** Preferences accessible in all the extension's commands */
declare type Preferences = ExtensionPreferences

declare namespace Preferences {
  /** Preferences accessible in the `dashboard` command */
  export type Dashboard = ExtensionPreferences & {}
  /** Preferences accessible in the `copy-weekly-digest` command */
  export type CopyWeeklyDigest = ExtensionPreferences & {}
}

declare namespace Preferences {
  namespace Widgets {
    export type UsageGauges = ExtensionPreferences & {
  /** Gauge Style - Draw gauges as rings with provider icons or precision dials. */
  "gaugeStyle": "ring" | "dial",
  /** Gauge Colors - Color gauges by quota pressure or each provider's brand accent. */
  "colorMode": "pressure" | "provider"
}
    export type UsageTrends = ExtensionPreferences & {
  /** Chart Range - Time span shown in each provider's burn chart. */
  "trendWindow": "7d" | "24h"
}
    export type LocalAgents = ExtensionPreferences & {
  /** Stats Window - Display rolling 7-day or 24-hour local coding agent metrics. */
  "agentWindow": "7d" | "24h"
}
    export type UpcomingResets = ExtensionPreferences & {
  /** Layout - Display upcoming resets as compact rows or wide tiles. */
  "listLayout": "rows" | "tiles"
}
  }
}

declare namespace Arguments {
  /** Arguments passed to the `dashboard` command */
  export type Dashboard = {}
  /** Arguments passed to the `copy-weekly-digest` command */
  export type CopyWeeklyDigest = {}
}

