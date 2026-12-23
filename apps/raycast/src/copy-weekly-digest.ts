import { Clipboard, getPreferenceValues, showHUD } from "@raycast/api";
import { buildWeeklyMarkdownDigest } from "./lib/format";
import { loadDashboardData } from "./lib/history";
import { loadLocalAgentSummary } from "./lib/local-agents";

interface DigestPreferences {
  historyPath?: string;
}

export default async function CopyWeeklyDigestCommand() {
  const prefs = getPreferenceValues<DigestPreferences>();
  const dashboard = await loadDashboardData(prefs.historyPath);
  const agents = await loadLocalAgentSummary();

  if (dashboard.accounts.length === 0 && !agents.hasActivity) {
    await showHUD("No local PULSARBAR data found yet");
    return;
  }

  const markdown = buildWeeklyMarkdownDigest(dashboard, agents);
  await Clipboard.copy(markdown);
  await showHUD("Copied PULSARBAR Weekly Digest to Clipboard");
}
