export type InlineToken =
  | { kind: 'text'; value: string }
  | { kind: 'bold'; value: string }
  | { kind: 'code'; value: string }
  | { kind: 'italic'; value: string }
  | { kind: 'link'; label: string; href: string; isCode?: boolean };

export interface ChangelogItem {
  tokens: InlineToken[];
  subitems: InlineToken[][];
}

export interface ChangelogSection {
  heading: string;
  tone: 'added' | 'perf' | 'security' | 'fixed' | 'other';
  items: ChangelogItem[];
}

export interface ChangelogRelease {
  version: string;
  tag: string;
  date: string;
  sections: ChangelogSection[];
}

function sectionTone(heading: string): ChangelogSection['tone'] {
  const lower = heading.trim().toLowerCase();
  if (lower.startsWith('add')) return 'added';
  if (lower.startsWith('perf')) return 'perf';
  if (lower.startsWith('sec')) return 'security';
  if (lower.startsWith('fix')) return 'fixed';
  return 'other';
}

function resolveLinkHref(rawHref: string, repoBaseUrl?: string | null): string | null {
  const trimmed = rawHref.trim();
  if (!trimmed || trimmed.includes('..')) return null;
  if (/^https:\/\/[^\s]+$/i.test(trimmed)) return trimmed;
  if (repoBaseUrl && /^[A-Za-z0-9._/-]+$/.test(trimmed)) {
    return `${repoBaseUrl.replace(/\/$/, '')}/blob/main/${trimmed.replace(/^\/+/, '')}`;
  }
  return null;
}

export function parseInlineTokens(line: string, repoBaseUrl?: string | null): InlineToken[] {
  const tokens: InlineToken[] = [];
  const pattern = /\[(`?[^\]`]+`?)\]\(([^)]+)\)|\*\*([^*]+)\*\*|`([^`]+)`|\*([^*]+)\*/g;
  let lastIndex = 0;

  for (const match of line.matchAll(pattern)) {
    const start = match.index ?? 0;
    if (start > lastIndex) {
      tokens.push({ kind: 'text', value: line.slice(lastIndex, start) });
    }
    if (match[1] !== undefined && match[2] !== undefined) {
      const rawLabel = match[1];
      const isCode = rawLabel.startsWith('`') && rawLabel.endsWith('`');
      const label = isCode ? rawLabel.slice(1, -1) : rawLabel;
      const href = resolveLinkHref(match[2], repoBaseUrl);
      if (href) {
        tokens.push({ kind: 'link', label, href, isCode });
      } else {
        tokens.push(isCode ? { kind: 'code', value: label } : { kind: 'text', value: label });
      }
    } else if (match[3] !== undefined) {
      tokens.push({ kind: 'bold', value: match[3] });
    } else if (match[4] !== undefined) {
      tokens.push({ kind: 'code', value: match[4] });
    } else if (match[5] !== undefined) {
      tokens.push({ kind: 'italic', value: match[5] });
    }
    lastIndex = start + match[0].length;
  }

  if (lastIndex < line.length) {
    tokens.push({ kind: 'text', value: line.slice(lastIndex) });
  }
  return tokens;
}

export function parseChangelog(markdown: string, repoBaseUrl?: string | null): ChangelogRelease[] {
  const releases: ChangelogRelease[] = [];
  let currentRelease: ChangelogRelease | null = null;
  let currentSection: ChangelogSection | null = null;
  let currentItem: ChangelogItem | null = null;

  for (const rawLine of markdown.split(/\r?\n/)) {
    const line = rawLine.trimEnd();
    const releaseMatch = /^## \[(\d+\.\d+\.\d+)\]\s*-\s*(\d{4}-\d{2}-\d{2})\s*$/.exec(line);
    if (releaseMatch) {
      currentRelease = {
        version: releaseMatch[1],
        tag: `v${releaseMatch[1]}`,
        date: releaseMatch[2],
        sections: [],
      };
      releases.push(currentRelease);
      currentSection = null;
      currentItem = null;
      continue;
    }

    const sectionMatch = /^### (.+)$/.exec(line);
    if (sectionMatch && currentRelease) {
      currentSection = {
        heading: sectionMatch[1].trim(),
        tone: sectionTone(sectionMatch[1]),
        items: [],
      };
      currentRelease.sections.push(currentSection);
      currentItem = null;
      continue;
    }

    const subBullet = /^  - (.+)$/.exec(line);
    if (subBullet && currentItem) {
      currentItem.subitems.push(parseInlineTokens(subBullet[1].trim(), repoBaseUrl));
      continue;
    }

    const topBullet = /^- (.+)$/.exec(line);
    if (topBullet && currentSection) {
      currentItem = {
        tokens: parseInlineTokens(topBullet[1].trim(), repoBaseUrl),
        subitems: [],
      };
      currentSection.items.push(currentItem);
    }
  }

  return releases;
}
