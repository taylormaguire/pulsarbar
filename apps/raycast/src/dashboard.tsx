import { Action, ActionPanel, Color, Icon, List, getPreferenceValues } from "@raycast/api";
import { useCallback, useEffect, useState } from "react";
import { openPulsarbarApp, openSafeLocalFolder } from "./lib/actions";
import {
  PROVIDER_META,
  buildUpcomingICS,
  buildWeeklyMarkdownDigest,
  formatAge,
  formatCountdown,
  formatPercent,
  formatTokens,
  formatUsd,
  gaugeColor,
  paceNoteForLimit,
} from "./lib/format";
import { loadDashboardData } from "./lib/history";
import { providerIcon } from "./lib/icons";
import { loadLocalAgentSummary } from "./lib/local-agents";
import type { DashboardData, LocalAgentSummary } from "./lib/types";

interface DashboardPreferences {
  displayMode?: "used" | "remaining";
  historyPath?: string;
}

export default function DashboardCommand() {
  const prefs = getPreferenceValues<DashboardPreferences>();
  const [showRemaining, setShowRemaining] = useState(prefs.displayMode === "remaining");
  const [isLoading, setIsLoading] = useState(true);
  const [dashboard, setDashboard] = useState<DashboardData | null>(null);
  const [agents, setAgents] = useState<LocalAgentSummary | null>(null);

  const reload = useCallback(async () => {
    setIsLoading(true);
    try {
      const dash = await loadDashboardData(prefs.historyPath);
      const ag = await loadLocalAgentSummary();
      setDashboard(dash);
      setAgents(ag);
    } finally {
      setIsLoading(false);
    }
  }, [prefs.historyPath]);

  useEffect(() => {
    void reload();
  }, [reload]);

  const now = new Date();
  const best = dashboard?.headroom[0] ?? null;
  const digest = dashboard ? buildWeeklyMarkdownDigest(dashboard, agents, now) : "";
  const ics = dashboard && dashboard.upcoming.length > 0 ? buildUpcomingICS(dashboard.upcoming, now) : "";

  const sharedActions = (
    <>
      <Action
        title={showRemaining ? "Switch to % Used" : "Switch to % Remaining"}
        icon={Icon.Switch}
        shortcut={{ modifiers: ["cmd"], key: "u" }}
        onAction={() => setShowRemaining((v) => !v)}
      />
      <Action
        title="Refresh Local Data"
        icon={Icon.ArrowClockwise}
        shortcut={{ modifiers: ["cmd"], key: "r" }}
        onAction={() => void reload()}
      />
      {digest ? (
        <Action.CopyToClipboard
          title="Copy Weekly Digest (Markdown)"
          content={digest}
          shortcut={{ modifiers: ["cmd", "shift"], key: "d" }}
        />
      ) : null}
      {ics ? <Action.CopyToClipboard title="Copy Resets Calendar (.ics)" content={ics} /> : null}
      <Action title="Launch PULSARBAR App" icon="extension-icon.png" onAction={openPulsarbarApp} />
    </>
  );

  return (
    <List
      isLoading={isLoading}
      navigationTitle="PULSARBAR · AI Usage Dashboard"
      searchBarPlaceholder="Filter providers, limits, repos, or resets…"
    >
      {!isLoading && (!dashboard || (dashboard.accounts.length === 0 && dashboard.gauges.length === 0)) ? (
        <List.EmptyView
          icon="extension-icon.png"
          title="No Local PULSARBAR Telemetry Found"
          description={dashboard?.error ?? "Open PULSARBAR once to capture AI subscription limits locally."}
          actions={<ActionPanel>{sharedActions}</ActionPanel>}
        />
      ) : null}

      {best ? (
        <List.Section title="Most Headroom Right Now">
          <List.Item
            id="best-headroom"
            icon={providerIcon(best.provider)}
            title={best.label}
            subtitle={`${best.bucketLabel} · ${Math.round(best.remainingPercent)}% remaining`}
            accessories={[
              { tag: { value: "RECOMMENDED", color: Color.Green } },
              ...(best.resetsAt ? [{ text: `resets in ${formatCountdown(best.resetsAt, now)}` }] : []),
            ]}
            actions={
              <ActionPanel>
                <Action.CopyToClipboard title={`Copy Best Provider (${best.provider})`} content={best.provider} />
                <Action.OpenInBrowser
                  title={`Open ${PROVIDER_META[best.provider].shortName} Usage Page`}
                  url={PROVIDER_META[best.provider].usageUrl}
                />
                {sharedActions}
              </ActionPanel>
            }
          />
        </List.Section>
      ) : null}

      {dashboard?.accounts.map((acc) => {
        const meta = PROVIDER_META[acc.provider];
        const headerSubtitle = [
          acc.plan,
          acc.weeklyPeak8w != null ? `8W peak ${Math.round(acc.weeklyPeak8w)}%` : null,
          acc.ampSpend8w != null ? `8W spend ${formatUsd(acc.ampSpend8w)}` : null,
          `Updated ${formatAge(acc.fetchedAt, now)}`,
        ]
          .filter(Boolean)
          .join(" · ");

        return (
          <List.Section key={acc.stableId} title={acc.title} subtitle={headerSubtitle}>
            {acc.limits.map((limit) => {
              const countdown = formatCountdown(limit.resetsAt, now);
              const pace = paceNoteForLimit(limit, now);
              return (
                <List.Item
                  key={`${acc.stableId}-${limit.id}`}
                  id={`${acc.stableId}-${limit.id}`}
                  icon={providerIcon(acc.provider)}
                  title={limit.name}
                  subtitle={pace ?? limit.resetLabel ?? undefined}
                  accessories={[
                    ...(countdown ? [{ text: `in ${countdown}` }] : []),
                    {
                      tag: {
                        value: `${formatPercent(limit.usedPercent, showRemaining)} ${showRemaining ? "left" : "used"}`,
                        color: gaugeColor(acc.provider, limit.usedPercent, "pressure"),
                      },
                    },
                  ]}
                  actions={
                    <ActionPanel>
                      <Action.OpenInBrowser title={`Open ${meta.shortName} Usage Page`} url={meta.usageUrl} />
                      <Action.CopyToClipboard
                        title="Copy Limit Status"
                        content={`${acc.title} · ${limit.name}: ${Math.round(limit.usedPercent)}% used${countdown ? ` (resets in ${countdown})` : ""}`}
                      />
                      {sharedActions}
                    </ActionPanel>
                  }
                />
              );
            })}
            {acc.credits.map((c, idx) => (
              <List.Item
                key={`${acc.stableId}-credit-${idx}`}
                id={`${acc.stableId}-credit-${idx}`}
                icon={{ source: Icon.Coins, tintColor: meta.color }}
                title={c.name}
                subtitle={c.detail ?? undefined}
                accessories={[{ text: c.value }]}
                actions={
                  <ActionPanel>
                    <Action.OpenInBrowser title={`Open ${meta.shortName} Usage Page`} url={meta.usageUrl} />
                    {sharedActions}
                  </ActionPanel>
                }
              />
            ))}
          </List.Section>
        );
      })}

      {agents && agents.hasActivity ? (
        <List.Section
          title="Local Coding Agents (7d)"
          subtitle={`${agents.combined7d.sessions} sessions · ${formatTokens(agents.combined7d.totalTokens)} tok · ${Math.round(agents.combined7d.cacheHitPercent)}% cache · ~${formatUsd(agents.combined7d.estimatedUsd)} API equiv.`}
        >
          {agents.claude7d.sessions > 0 ? (
            <List.Item
              id="agent-claude"
              icon={providerIcon("claude")}
              title="Claude Code (Local)"
              subtitle={`24h: ${agents.claude24h.sessions}s · ${formatTokens(agents.claude24h.totalTokens)} tok`}
              accessories={[
                { text: `${agents.claude7d.sessions}s · ${formatTokens(agents.claude7d.totalTokens)}` },
                { tag: { value: `~${formatUsd(agents.claude7d.estimatedUsd)}`, color: "#D97757" } },
              ]}
              actions={<ActionPanel>{sharedActions}</ActionPanel>}
            />
          ) : null}
          {agents.codex7d.sessions > 0 ? (
            <List.Item
              id="agent-codex"
              icon={providerIcon("codex")}
              title="Codex CLI (Local)"
              subtitle={`24h: ${agents.codex24h.sessions}s · ${formatTokens(agents.codex24h.totalTokens)} tok`}
              accessories={[
                { text: `${agents.codex7d.sessions}s · ${formatTokens(agents.codex7d.totalTokens)}` },
                { tag: { value: `~${formatUsd(agents.codex7d.estimatedUsd)}`, color: "#10A37F" } },
              ]}
              actions={<ActionPanel>{sharedActions}</ActionPanel>}
            />
          ) : null}
          {agents.combined7d.repos.slice(0, 5).map((repo) => (
            <List.Item
              key={`repo-${repo.name}`}
              id={`repo-${repo.name}`}
              icon={{ source: Icon.Folder, tintColor: Color.Blue }}
              title={repo.name}
              subtitle={`${repo.sessions} session${repo.sessions === 1 ? "" : "s"}`}
              accessories={[
                { text: `${formatTokens(repo.tokens)} tok` },
                { tag: { value: `~${formatUsd(repo.estimatedUsd)}`, color: Color.SecondaryText } },
              ]}
              actions={
                <ActionPanel>
                  {repo.path ? (
                    <Action
                      title={`Open ${repo.name} in Finder`}
                      icon={Icon.Finder}
                      onAction={() => void openSafeLocalFolder(repo.path)}
                    />
                  ) : null}
                  <Action.CopyToClipboard title="Copy Repo Name" content={repo.name} />
                  {sharedActions}
                </ActionPanel>
              }
            />
          ))}
        </List.Section>
      ) : null}

      {dashboard && dashboard.upcoming.length > 0 ? (
        <List.Section title="Upcoming Resets & Expiring Vouchers">
          {dashboard.upcoming.slice(0, 8).map((ev) => (
            <List.Item
              key={ev.id}
              id={ev.id}
              icon={
                ev.kind === "voucher-expiry"
                  ? { source: Icon.Clock, tintColor: ev.urgent ? Color.Red : Color.Orange }
                  : providerIcon(ev.provider)
              }
              title={ev.title}
              subtitle={ev.detail}
              accessories={[
                {
                  tag: {
                    value: `in ${formatCountdown(ev.date, now)}`,
                    color: ev.urgent ? Color.Red : Color.SecondaryText,
                  },
                },
              ]}
              actions={
                <ActionPanel>
                  <Action.OpenInBrowser
                    title={`Open ${PROVIDER_META[ev.provider].shortName} Usage Page`}
                    url={PROVIDER_META[ev.provider].usageUrl}
                  />
                  {sharedActions}
                </ActionPanel>
              }
            />
          ))}
        </List.Section>
      ) : null}
    </List>
  );
}
