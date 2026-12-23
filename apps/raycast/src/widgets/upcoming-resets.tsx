import { Action, ActionPanel, Color, Icon, Widget, getPreferenceValues } from "@raycast/api";
import { useEffect, useState } from "react";
import { openPulsarbarApp, openPulsarbarDashboard } from "../lib/actions";
import {
  PROVIDER_META,
  buildUpcomingICS,
  formatCountdown,
} from "../lib/format";
import { loadUpcomingFast } from "../lib/history";
import { providerIcon } from "../lib/icons";
import type { DashboardData } from "../lib/types";

interface UpcomingResetsPreferences {
  historyPath?: string;
  listLayout?: "rows" | "tiles";
}

export default function UpcomingResetsWidget() {
  const prefs = getPreferenceValues<UpcomingResetsPreferences>();
  const layout = prefs.listLayout === "tiles" ? Widget.List.Layout.Tiles : Widget.List.Layout.Rows;

  const [isLoading, setIsLoading] = useState(true);
  const [data, setData] = useState<DashboardData | null>(null);

  useEffect(() => {
    let cancelled = false;
    loadUpcomingFast(prefs.historyPath)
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
  const best = data?.headroom[0] ?? null;
  const upcoming = (data?.upcoming ?? []).slice(0, best ? 11 : 12);
  const ics = upcoming.length > 0 ? buildUpcomingICS(upcoming, now) : "";

  const rootActions = (
    <ActionPanel>
      <Action title="Open AI Usage Dashboard" icon={Icon.AppWindow} onAction={openPulsarbarDashboard} />
      {best ? <Action.CopyToClipboard title={`Copy Best Provider (${best.provider})`} content={best.provider} /> : null}
      {ics ? <Action.CopyToClipboard title="Copy Resets Calendar (.ics)" content={ics} /> : null}
      <Action title="Launch PULSARBAR App" icon="extension-icon.png" onAction={openPulsarbarApp} />
    </ActionPanel>
  );

  const hasItems = best !== null || upcoming.length > 0;

  return (
    <Widget.List isLoading={isLoading} layout={layout} actions={rootActions}>
      {!hasItems ? (
        <Widget.EmptyState
          title="No Upcoming Resets"
          subtitle={data?.error ?? "Open PULSARBAR once to track quota resets and headroom."}
        />
      ) : (
        <>
          {best ? (
            <Widget.List.Item
              key="most-headroom"
              id="most-headroom"
              title={`Best Headroom · ${best.label}`}
              subtitle={{ value: `${Math.round(best.remainingPercent)}% left`, color: Color.Green }}
              icon={providerIcon(best.provider)}
              accessories={[{ text: best.bucketLabel }]}
              actions={
                <ActionPanel>
                  <Action.CopyToClipboard
                    title={`Copy Provider ID (${best.provider})`}
                    content={best.provider}
                  />
                  <Action title="Open AI Usage Dashboard" icon={Icon.AppWindow} onAction={openPulsarbarDashboard} />
                  <Action.OpenInBrowser
                    title={`Open ${PROVIDER_META[best.provider].shortName} Usage Page`}
                    url={PROVIDER_META[best.provider].usageUrl}
                  />
                  <Action title="Launch PULSARBAR App" icon="extension-icon.png" onAction={openPulsarbarApp} />
                </ActionPanel>
              }
            />
          ) : null}
          {upcoming.map((ev) => (
            <Widget.List.Item
              key={ev.id}
              id={ev.id}
              title={ev.title}
              subtitle={ev.detail}
              icon={
                ev.kind === "voucher-expiry"
                  ? { source: Icon.Clock, tintColor: ev.urgent ? Color.Red : Color.Orange }
                  : providerIcon(ev.provider)
              }
              accessories={[
                {
                  text: {
                    value: `in ${formatCountdown(ev.date, now)}`,
                    color: ev.urgent ? Color.Red : Color.SecondaryText,
                  },
                },
              ]}
              actions={
                <ActionPanel>
                  <Action title="Open AI Usage Dashboard" icon={Icon.AppWindow} onAction={openPulsarbarDashboard} />
                  <Action.OpenInBrowser
                    title={`Open ${PROVIDER_META[ev.provider].shortName} Usage Page`}
                    url={PROVIDER_META[ev.provider].usageUrl}
                  />
                  {ics ? <Action.CopyToClipboard title="Copy Resets Calendar (.ics)" content={ics} /> : null}
                  <Action title="Launch PULSARBAR App" icon="extension-icon.png" onAction={openPulsarbarApp} />
                </ActionPanel>
              }
            />
          ))}
        </>
      )}
    </Widget.List>
  );
}
