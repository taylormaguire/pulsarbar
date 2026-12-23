export interface PlatformArtifact {
  id: 'macos' | 'windows' | 'ubuntu' | 'omarchy' | 'linux' | 'cli' | 'raycast' | 'vscode';
  name: string;
  subtitle: string;
  arch: string;
  runtime: string;
  badge: string;
  filenames: string[];
  installHint: string;
}

export const SITE_CONFIG = {
  brand: {
    name: 'PULSARBAR',
    displayName: 'PulsarBar',
    formerName: 'AI Bar',
    tagline: 'Orbital telemetry for every AI limit.',
    description:
      'Open-source, local-first menu bar app, desktop widgets, Raycast widgets, VS Code extension, and terminal TUI/CLI for Claude, ChatGPT/Codex, Gemini/Antigravity, Grok, AMP Code, GitHub Copilot, local Claude Code, Codex, Gemini CLI & OpenCode telemetry, and OpenRouter credits. Live pace ticks, Claude Code statusLine, --watch hooks, quiet-hours reset alerts, .ics timeline export, zero-cloud folder sync, 8-tool MCP server, and 26-week history—with zero telemetry.',
    version: '0.6.2',
    license: 'MIT',
  },
  github: {
    owner: 'taylormaguire',
    repo: 'pulsarbar',
  },
  seo: {
    // Temporarily disabled pre-launch to block search engines and AI crawlers.
    // Flip to true (and remove X-Robots-Tag / TDM-Reservation from public/_headers)
    // when ready to launch publicly.
    allowIndexing: false,
  },
} as const;

export function getGitHubUrls(owner: string = SITE_CONFIG.github.owner, repo: string = SITE_CONFIG.github.repo) {
  if (!/^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,37}[a-zA-Z0-9])?$/.test(owner)
      || !/^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,99}$/.test(repo)) return null;
  const base = `https://github.com/${owner}/${repo}`;
  return {
    repo: base,
    releases: `${base}/releases`,
    issues: `${base}/issues`,
    license: `${base}/blob/main/LICENSE`,
    downloadAsset: (tag: string, filename: string) =>
      `${base}/releases/download/${encodeURIComponent(tag)}/${encodeURIComponent(filename)}`,
  };
}

export const PLATFORM_ARTIFACTS: PlatformArtifact[] = [
  {
    id: 'macos',
    name: 'macOS',
    subtitle: 'Menu Bar, Widgets & Floating HUD',
    arch: 'Apple Silicon · macOS 14+',
    runtime: 'SwiftUI · Desktop Widgets · ⌥⌘P / ⌥⌘W',
    badge: 'Swift Native',
    filenames: ['PULSARBAR-{version}-macos-arm64.dmg'],
    installHint: 'Drag PULSARBAR.app to /Applications — includes live menu bar % and Desktop Widgets.',
  },
  {
    id: 'windows',
    name: 'Windows',
    subtitle: 'Rust + Tauri v2 Installer',
    arch: 'Windows 10/11 · x64',
    runtime: 'NSIS Setup (.exe) & Portable Zip',
    badge: 'Windows x64',
    filenames: ['PULSARBAR-{version}-windows-x64-setup.exe', 'PULSARBAR-{version}-windows-x64-portable.zip'],
    installHint: 'Check the publisher before running the installer.',
  },
  {
    id: 'ubuntu',
    name: 'Ubuntu / Debian',
    subtitle: 'Rust + Tauri v2 Package',
    arch: 'Linux · amd64',
    runtime: 'Native .deb · WebKitGTK 4.1',
    badge: 'Debian',
    filenames: ['PULSARBAR-{version}-ubuntu-amd64.deb'],
    installHint: 'sudo apt install ./{file}',
  },
  {
    id: 'omarchy',
    name: 'Omarchy / Arch',
    subtitle: 'Native Pacman + Theme Sync',
    arch: 'Linux · x86_64',
    runtime: 'Zstandard Package (.pkg.tar.zst)',
    badge: 'Arch Linux',
    filenames: ['PULSARBAR-{version}-omarchy-x86_64.pkg.tar.zst'],
    installHint: 'sudo pacman -U ./{file}',
  },
  {
    id: 'linux',
    name: 'Linux Binary',
    subtitle: 'Standalone Rust ELF Executable',
    arch: 'Linux · x86_64',
    runtime: 'Rust + Tauri v2 Binary',
    badge: 'ELF',
    filenames: ['ai-bar-linux-x64'],
    installHint: 'chmod +x ./ai-bar-linux-x64 && ./ai-bar-linux-x64',
  },
  {
    id: 'cli',
    name: 'Terminal TUI / CLI',
    subtitle: 'Cosmic TUI, Status Bars & MCP Server',
    arch: 'macOS · Linux · Windows',
    runtime: '3–7 MB Binary · Claude statusLine · Waybar · tmux · --mcp',
    badge: 'TUI / CLI',
    filenames: ['pulsarbar-macos-universal', 'pulsarbar-linux-x64', 'pulsarbar-linux-arm64', 'pulsarbar-windows-x64.exe'],
    installHint: 'pulsarbar --demo',
  },
  {
    id: 'raycast',
    name: 'Raycast Widgets',
    subtitle: '4 Native Root Search Widgets',
    arch: 'macOS · Windows · Raycast v2.16+',
    runtime: 'Gauges · Charts · Local Agents · Resets & Headroom',
    badge: 'Raycast',
    filenames: ['PULSARBAR-{version}-raycast.zip'],
    installHint: 'Unzip and import via Raycast ("Import Extension") — zero network.',
  },
  {
    id: 'vscode',
    name: 'VS Code / Cursor',
    subtitle: 'Zero-Dependency Status Bar Extension',
    arch: 'VS Code · Cursor · Windsurf · Antigravity',
    runtime: 'Zero npm deps · Zero network · <5 ms local snapshot',
    badge: 'VSIX',
    filenames: ['PULSARBAR-{version}-vscode.vsix'],
    installHint: 'code --install-extension {file}',
  },
];

export const PROVIDERS = [
  {
    id: 'claude',
    name: 'Claude',
    vendor: 'Anthropic',
    color: '#D97757',
    glow: 'rgba(217, 119, 87, 0.24)',
    icon: '/icons/claude-icon.ico',
    tagline: 'Session, Weekly & Claude Code Telemetry',
    summary: 'Track 5-hour bursts, 7-day model caps, extra credits, billing renewals, and local Claude Code sessions.',
    tags: ['5h & 7d caps', 'Claude Code', 'Auto billing'],
    metrics: [
      '5-hour session, rolling 7-day all-models & Sonnet / Opus / Fable weekly caps',
      'Cloud session credits, monthly spend, usage-credit status & manual resets',
      'Automatic billing renewal date lookup (claude.ai/settings/billing) + CLI tier detection',
      'Progressive hydration displays limits immediately while balances finish loading',
    ],
    authModel: 'Isolated persistent sign-in per account',
  },
  {
    id: 'codex',
    name: 'ChatGPT / Codex',
    vendor: 'OpenAI',
    color: '#10A37F',
    glow: 'rgba(16, 163, 127, 0.24)',
    icon: '/icons/codex-icon.png',
    invertInDark: true,
    tagline: 'Codex Quotas, Local Rollouts & Reset Vouchers',
    summary: 'Track primary and secondary Codex windows, GPT reserve capacity, local Codex CLI per-repo sessions, and expiring reset vouchers.',
    tags: ['Weekly & 5h', 'Codex CLI stats', 'Reset vouchers'],
    metrics: [
      'Primary & secondary Codex weekly + 5-hour rate-limit windows',
      'GPT reserve capacity & remaining Codex usage credit balance',
      'Manual full-reset voucher inventory with 7-day expiry alerts',
      'Multi-account isolated CLI directories for personal + work',
    ],
    authModel: 'Local isolated Codex CLI profile',
  },
  {
    id: 'gemini',
    name: 'Gemini / Antigravity',
    vendor: 'Google',
    color: '#4F8EF7',
    glow: 'rgba(79, 142, 247, 0.24)',
    icon: '/icons/gemini-icon.png',
    tagline: 'Dual-Family Quota Buckets',
    summary: 'Monitor Gemini and partner model buckets passively straight from your local Antigravity CLI.',
    tags: ['Gemini', 'Partner models', 'Zero-prompt'],
    metrics: [
      'Separate Gemini model group & Claude/GPT partner model buckets',
      'Synchronized 5-hour session and weekly countdown rings',
      'Direct local Antigravity CLI (agy) quota decoding',
      'Zero prompt overhead — reads allowances passively',
    ],
    authModel: 'Local Antigravity CLI profile',
  },
  {
    id: 'grok',
    name: 'Grok',
    vendor: 'xAI',
    color: '#B4C0D4',
    glow: 'rgba(180, 192, 212, 0.24)',
    icon: '/icons/grok-icon.svg',
    tagline: 'SuperGrok, Build Models & Reasoning Caps',
    summary: 'Follow Weekly SuperGrok limits, Build Models, Think & Heavy allowances, and extra credits without prompting.',
    tags: ['SuperGrok', 'Think & Heavy', 'Extra credits'],
    metrics: [
      'Weekly SuperGrok limit, Grok Build Models & Other Models windows',
      'Dedicated Think, Heavy & DeepSearch allowance tracking',
      'Extra Usage Credits, detected plan badge & automatic billing renewal lookup',
      'Reads reported grok.com/dashboard/usage quotas only—never prompts',
    ],
    authModel: 'Isolated persistent sign-in per account',
  },
  {
    id: 'amp',
    name: 'AMP Code',
    vendor: 'Sourcegraph',
    color: '#A78BFA',
    glow: 'rgba(167, 139, 250, 0.24)',
    icon: '/icons/amp-icon.png',
    tagline: 'Credits, Orb Hours & 8-Week Cost',
    summary: 'Watch personal and workspace USD balances, included Orb compute hours, and 8-week spend history.',
    tags: ['USD credits', 'Orb hours', '8-week cost'],
    metrics: [
      'Personal & workspace USD credit balances at a glance',
      'Included Orb compute hours & Agent allowance burn meters',
      '8-week historical cost, token & Orb-hour import & bar charts',
      'Access token sealed in macOS Keychain / OS keyring',
    ],
    authModel: 'OS Keychain / Credential Manager',
  },
] as const;
