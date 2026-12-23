import { Action, ActionPanel, Icon, Widget, getPreferenceValues } from "@raycast/api";
import { useEffect, useState } from "react";
import { openPulsarbarApp, openPulsarbarDashboard } from "../lib/actions";
import {
  PROVIDER_META,
  formatAge,
  formatCountdown,
  formatPercent,
  gaugeColor,
} from "../lib/format";
import { loadGaugesFast } from "../lib/history";
import { providerIcon } from "../lib/icons";
import type { DashboardData } from "../lib/types";

interface UsageGaugesPreferences {
  displayMode?: "used" | "remaining";
  historyPath?: string;
  gaugeStyle?: "ring" | "dial";
  colorMode?: "pressure" | "provider";
}

export default function UsageGaugesWidget() {
  const prefs = getPreferenceValues<UsageGaugesPreferences>();
  const showRemaining = prefs.displayMode === "remaining";
  const gaugeStyle = prefs.gaugeStyle === "dial" ? "dial" : "ring";
  const colorMode = prefs.colorMode === "provider" ? "provider" : "pressure";

  const [isLoading, setIsLoading] = useState(true);
  const [data, setData] = useState<DashboardData | null>(null);

  useEffect(() => {
    let cancelled = false;
    loadGaugesFast(prefs.historyPath)
      .then((result) => {
        if (!cancelled) {
          setData(result);
          setIsLoading(false);
        }
      })
      .catch(() => {
        if (!cancelled) {
          setData(null);
          setIsLoading(false);
        }
      });
    return () => {
      cancelled = true;
    };
  }, [prefs.historyPath]);

  const now = new Date();
  const gauges = (data?.gauges ?? []).slice(0, 12);
  const rootActions = (
    <ActionPanel>
      <Action title="Open AI Usage Dashboard" icon={Icon.AppWindow} onAction={openPulsarbarDashboard} />
      <Action title="Launch PULSARBAR App" icon="extension-icon.png" onAction={openPulsarbarApp} />
    </ActionPanel>
  );

  return (
    <Widget.Gauges isLoading={isLoading} variant={gaugeStyle} actions={rootActions}>
      {gauges.length === 0 ? (
        <Widget.EmptyState
          title="No PULSARBAR Data Yet"
          subtitle={data?.error ?? "Open PULSARBAR once to capture local AI quotas."}
        />
      ) : (
        gauges.map((g) => {
          const pct = showRemaining ? g.remainingPercent : g.usedPercent;
          const fraction = Math.max(0, Math.min(1, pct / 100));
          const countdown = formatCountdown(g.resetsAt, now);
          const subtitle =
            gaugeStyle === "ring"
              ? countdown
                ? `${g.shortTitle} · ${countdown}`
                : `${g.shortTitle} · ${g.bucketLabel}`
              : countdown
                ? `${g.bucketLabel} · resets ${countdown}`
                : g.bucketLabel;

          const tooltipParts = [
            `${g.title} · ${g.bucketLabel}`,
            `${Math.round(g.usedPercent)}% used (${Math.round(g.remainingPercent)}% left)`,
          ];
          if (countdown) tooltipParts.push(`Resets in ${countdown}`);
          if (g.paceNote) tooltipParts.push(g.paceNote);
          if (g.isStale) tooltipParts.push(`Updated ${formatAge(g.fetchedAt, now)}`);

          const statusLine = `${g.title} (${g.bucketLabel}): ${Math.round(g.usedPercent)}% used${
            countdown ? `, resets in ${countdown}` : ""
          }`;

          return (
            <Widget.Gauges.Item
              key={g.id}
              id={g.id}
              title={gaugeStyle === "dial" ? g.shortTitle : g.title}
              subtitle={subtitle}
              value={formatPercent(g.usedPercent, showRemaining)}
              fraction={fraction}
              icon={gaugeStyle === "ring" ? providerIcon(g.provider) : undefined}
              color={gaugeColor(g.provider, g.usedPercent, colorMode)}
              isStale={g.isStale}
              tooltip={tooltipParts.join(" · ")}
              actions={
                <ActionPanel>
                  <Action title="Open AI Usage Dashboard" icon={Icon.AppWindow} onAction={openPulsarbarDashboard} />
                  <Action.OpenInBrowser
                    title={`Open ${PROVIDER_META[g.provider].shortName} Usage Page`}
                    url={PROVIDER_META[g.provider].usageUrl}
                  />
                  <Action title="Launch PULSARBAR App" icon="extension-icon.png" onAction={openPulsarbarApp} />
                  <Action.CopyToClipboard title="Copy Quota Status" content={statusLine} />
                </ActionPanel>
              }
            />
          );
        })
      )}
    </Widget.Gauges>
  );
}
