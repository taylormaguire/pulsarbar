import { Action, ActionPanel, Icon, Widget, getPreferenceValues } from "@raycast/api";
import { useEffect, useState } from "react";
import { openPulsarbarApp, openPulsarbarDashboard } from "../lib/actions";
import { PROVIDER_META, formatPercent, gaugeColor } from "../lib/format";
import { loadDashboardData } from "../lib/history";
import type { DashboardData } from "../lib/types";

interface UsageTrendsPreferences {
  displayMode?: "used" | "remaining";
  historyPath?: string;
  trendWindow?: "7d" | "24h";
}

export default function UsageTrendsWidget() {
  const prefs = getPreferenceValues<UsageTrendsPreferences>();
  const showRemaining = prefs.displayMode === "remaining";
  const windowHours = prefs.trendWindow === "24h" ? 24 : 24 * 7;

  const [isLoading, setIsLoading] = useState(true);
  const [data, setData] = useState<DashboardData | null>(null);

  useEffect(() => {
    let cancelled = false;
    loadDashboardData(prefs.historyPath)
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

  const nowMs = Date.now();
  const startMs = nowMs - windowHours * 3600 * 1000;

  const chartAccounts = (data?.accounts ?? [])
    .map((acc) => {
      const points = acc.trendPoints
        .filter((p) => p.time >= startMs && p.time <= nowMs + 60_000)
        .map((p) => ({
          time: p.time,
          value: p.value === null ? null : showRemaining ? Math.round((100 - p.value) * 10) / 10 : p.value,
        }));
      const realValues = points.map((p) => p.value).filter((v): v is number => v !== null);
      const latestRaw = acc.limits.reduce((max, l) => Math.max(max, l.usedPercent), 0);
      const peakUsed = acc.trendPoints
        .filter((p) => p.time >= startMs && p.value !== null)
        .reduce((max, p) => Math.max(max, p.value ?? 0), latestRaw);
      return { acc, points, hasLine: realValues.length >= 2, latestRaw, peakUsed };
    })
    .filter((item) => item.acc.limits.length > 0 || item.hasLine)
    .slice(0, 12);

  const rootActions = (
    <ActionPanel>
      <Action title="Open AI Usage Dashboard" icon={Icon.AppWindow} onAction={openPulsarbarDashboard} />
      <Action title="Launch PULSARBAR App" icon="extension-icon.png" onAction={openPulsarbarApp} />
    </ActionPanel>
  );

  return (
    <Widget.Charts isLoading={isLoading} actions={rootActions}>
      {chartAccounts.length === 0 ? (
        <Widget.EmptyState
          title="No Quota History Yet"
          subtitle={data?.error ?? "PULSARBAR records 15-minute burn curves automatically."}
        />
      ) : (
        chartAccounts.map(({ acc, points, latestRaw, peakUsed }) => (
          <Widget.Charts.Item
            key={acc.stableId}
            id={acc.stableId}
            title={acc.shortTitle}
            accessories={[
              {
                text: {
                  value: formatPercent(latestRaw, showRemaining),
                  color: gaugeColor(acc.provider, latestRaw, "pressure"),
                },
              },
              {
                text: `pk ${Math.round(peakUsed)}%`,
                tooltip: `${windowHours === 24 ? "24h" : "7d"} peak used · dashed line at ${showRemaining ? "20% left" : "80% used"}`,
              },
            ]}
            color={PROVIDER_META[acc.provider].color}
            points={points}
            start={startMs}
            end={nowMs}
            min={0}
            max={100}
            referenceLine={showRemaining ? 20 : 80}
            actions={
              <ActionPanel>
                <Action title="Open AI Usage Dashboard" icon={Icon.AppWindow} onAction={openPulsarbarDashboard} />
                <Action.OpenInBrowser
                  title={`Open ${PROVIDER_META[acc.provider].shortName} Usage Page`}
                  url={PROVIDER_META[acc.provider].usageUrl}
                />
                <Action title="Launch PULSARBAR App" icon="extension-icon.png" onAction={openPulsarbarApp} />
              </ActionPanel>
            }
          />
        ))
      )}
    </Widget.Charts>
  );
}
