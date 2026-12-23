export type ProviderId = "claude" | "codex" | "gemini" | "amp" | "grok";

export interface UsageLimit {
  id: string;
  name: string;
  shortName: string;
  usedPercent: number;
  remainingPercent: number;
  resetsAt: Date | null;
  windowMs: number | null;
  resetLabel: string | null;
  isPartnerBucket?: boolean;
}

export interface CreditBalance {
  name: string;
  value: string;
  detail: string | null;
}

export interface ManualResetVoucher {
  name: string;
  expiresAt: Date | null;
}

export interface TrendPoint {
  time: number;
  value: number | null;
}

export interface ProviderAccount {
  stableId: string;
  provider: ProviderId;
  accountIndex: number;
  title: string;
  shortTitle: string;
  plan: string | null;
  fetchedAt: Date;
  limits: UsageLimit[];
  credits: CreditBalance[];
  resetCount: number | null;
  resets: ManualResetVoucher[];
  weeklyPeak8w: number | null;
  weeklyAvg8w: number | null;
  recordedWeeks8w: number;
  ampSpend8w: number | null;
  ampOrbHours8w: number | null;
  trendPoints: TrendPoint[];
}

export interface GaugeSummary {
  id: string;
  provider: ProviderId;
  title: string;
  shortTitle: string;
  bucketLabel: string;
  usedPercent: number;
  remainingPercent: number;
  resetsAt: Date | null;
  fetchedAt: Date;
  isStale: boolean;
  paceNote: string | null;
  isPartnerBucket?: boolean;
}

export interface HeadroomCandidate {
  id: string;
  provider: ProviderId;
  label: string;
  bucketLabel: string;
  usedPercent: number;
  remainingPercent: number;
  resetsAt: Date | null;
}

export interface UpcomingEvent {
  id: string;
  kind: "quota-reset" | "voucher-expiry";
  provider: ProviderId;
  title: string;
  detail: string;
  date: Date;
  urgent: boolean;
}

export interface RepoStat {
  name: string;
  path?: string;
  sessions: number;
  tokens: number;
  estimatedUsd: number;
}

export interface AgentWindowStats {
  sessions: number;
  messages: number;
  inputTokens: number;
  outputTokens: number;
  cacheReadTokens: number;
  cacheCreationTokens: number;
  totalTokens: number;
  cacheHitPercent: number;
  estimatedUsd: number;
  topModel: string | null;
  repos: RepoStat[];
}

export interface LocalAgentSummary {
  claude24h: AgentWindowStats;
  claude7d: AgentWindowStats;
  codex24h: AgentWindowStats;
  codex7d: AgentWindowStats;
  gemini24h?: AgentWindowStats;
  gemini7d?: AgentWindowStats;
  opencode24h?: AgentWindowStats;
  opencode7d?: AgentWindowStats;
  combined24h: AgentWindowStats;
  combined7d: AgentWindowStats;
  hasActivity: boolean;
}

export interface DashboardData {
  accounts: ProviderAccount[];
  gauges: GaugeSummary[];
  headroom: HeadroomCandidate[];
  upcoming: UpcomingEvent[];
  sourcePath: string | null;
  updatedAt: Date | null;
  error: string | null;
}
