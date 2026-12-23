import { Action, ActionPanel, Icon, LaunchType, Widget, getPreferenceValues, launchCommand } from "@raycast/api";
import { useEffect, useState } from "react";
import { openPulsarbarApp, openPulsarbarDashboard, openSafeLocalFolder } from "../lib/actions";
import { formatTokens, formatUsd } from "../lib/format";
import { loadLocalAgentSummary } from "../lib/local-agents";
import type { LocalAgentSummary } from "../lib/types";

interface LocalAgentsPreferences {
  agentWindow?: "7d" | "24h";
}

export default function LocalAgentsWidget() {
  const prefs = getPreferenceValues<LocalAgentsPreferences>();
  const is24h = prefs.agentWindow === "24h";
  const winLabel = is24h ? "24h" : "7d";

  const [isLoading, setIsLoading] = useState(true);
  const [agents, setAgents] = useState<LocalAgentSummary | null>(null);

  useEffect(() => {
    let cancelled = false;
    loadLocalAgentSummary()
      .then((agentRes) => {
        if (!cancelled) {
          setAgents(agentRes);
          setIsLoading(false);
        }
      })
      .catch(() => {
        if (!cancelled) {
          setIsLoading(false);
        }
      });
    return () => {
      cancelled = true;
    };
  }, []);

  const stats = agents ? (is24h ? agents.combined24h : agents.combined7d) : null;
  const claudeStats = agents ? (is24h ? agents.claude24h : agents.claude7d) : null;
  const codexStats = agents ? (is24h ? agents.codex24h : agents.codex7d) : null;
  const geminiStats = agents ? (is24h ? agents.gemini24h : agents.gemini7d) : null;
  const opencodeStats = agents ? (is24h ? agents.opencode24h : agents.opencode7d) : null;
  const topRepo = stats?.repos[0] ?? null;

  const copyDigestAction = (
    <Action
      title="Copy Weekly Digest (Markdown)"
      icon={Icon.Clipboard}
      onAction={() => void launchCommand({ name: "copy-weekly-digest", type: LaunchType.UserInitiated })}
    />
  );

  const rootActions = (
    <ActionPanel>
      <Action title="Open AI Usage Dashboard" icon={Icon.AppWindow} onAction={openPulsarbarDashboard} />
      {copyDigestAction}
      <Action title="Launch PULSARBAR App" icon="extension-icon.png" onAction={openPulsarbarApp} />
    </ActionPanel>
  );

  const hasData = stats !== null && (stats.sessions > 0 || stats.totalTokens > 0);
  const breakdownParts = [
    claudeStats && claudeStats.totalTokens > 0 ? `Claude Code: ${claudeStats.sessions}s · ${formatTokens(claudeStats.totalTokens)}` : null,
    codexStats && codexStats.totalTokens > 0 ? `Codex CLI: ${codexStats.sessions}s · ${formatTokens(codexStats.totalTokens)}` : null,
    geminiStats && geminiStats.totalTokens > 0 ? `Gemini CLI: ${geminiStats.sessions}s · ${formatTokens(geminiStats.totalTokens)}` : null,
    opencodeStats && opencodeStats.totalTokens > 0 ? `OpenCode: ${opencodeStats.sessions}s · ${formatTokens(opencodeStats.totalTokens)}` : null,
  ].filter(Boolean);
  const breakdownTooltip = breakdownParts.length ? breakdownParts.join(" | ") : undefined;

  return (
    <Widget.Stats isLoading={isLoading} actions={rootActions}>
      {!hasData || !stats ? (
        <Widget.EmptyState
          title={`No Local Agent Activity (${winLabel})`}
          subtitle="Scans local Claude Code, Codex CLI, Gemini CLI & OpenCode sessions — zero network."
        />
      ) : (
        <>
          <Widget.Stats.Item
            id="agent-tokens"
            title={`${winLabel} Tokens`}
            value={formatTokens(stats.totalTokens)}
            tooltip={breakdownTooltip}
            actions={rootActions}
          />
          <Widget.Stats.Item
            id="agent-cache"
            title="Cache Hit"
            value={`${Math.round(stats.cacheHitPercent)}%`}
            fraction={Math.max(0, Math.min(1, stats.cacheHitPercent / 100))}
            color="#10A37F"
            tooltip={`${formatTokens(stats.cacheReadTokens)} cached prompt reads`}
            actions={rootActions}
          />
          <Widget.Stats.Item
            id="agent-cost"
            title={`${stats.sessions} Sessions · API Eq.`}
            value={formatUsd(stats.estimatedUsd)}
            color="#D97757"
            tooltip={
              stats.topModel
                ? `Est. unbundled API equivalent · Top model: ${stats.topModel}`
                : "Est. unbundled API equivalent"
            }
            actions={rootActions}
          />
          {topRepo ? (
            <Widget.Stats.Item
              id={`repo-${topRepo.name}`}
              title={`Top Repo · ${formatTokens(topRepo.tokens)}`}
              value={topRepo.name.length > 14 ? `${topRepo.name.slice(0, 13)}…` : topRepo.name}
              color="#4F8EF7"
              tooltip={`${topRepo.name}: ${topRepo.sessions} sessions · ${formatTokens(topRepo.tokens)} tokens · ~${formatUsd(topRepo.estimatedUsd)}`}
              actions={
                <ActionPanel>
                  {topRepo.path ? (
                    <Action
                      title={`Open ${topRepo.name} Folder`}
                      icon={Icon.Finder}
                      onAction={() => void openSafeLocalFolder(topRepo.path)}
                    />
                  ) : null}
                  <Action title="Open AI Usage Dashboard" icon={Icon.AppWindow} onAction={openPulsarbarDashboard} />
                  {copyDigestAction}
                </ActionPanel>
              }
            />
          ) : null}
        </>
      )}
    </Widget.Stats>
  );
}
