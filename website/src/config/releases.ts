import { getGitHubUrls, PLATFORM_ARTIFACTS } from './site.ts';

type GitHubAsset = {
  name: string;
  size: number;
  state: string;
  digest: string;
  browser_download_url: string;
};

const allowedCDNs = new Set(['https://release-assets.githubusercontent.com', 'https://objects.githubusercontent.com']);
const manifestLimit = 64 * 1024;
const requestHeaders = { 'User-Agent': 'PulsarBar-Website' } as const;

async function readLimited(response: Response, limit: number): Promise<Uint8Array<ArrayBuffer>> {
  const contentLength = response.headers.get('content-length');
  if (!response.ok || !response.body || (contentLength !== null && Number(contentLength) > limit)) {
    await response.body?.cancel().catch(() => {});
    throw new Error('Invalid release response');
  }
  const reader = response.body.getReader();
  const chunks: Uint8Array[] = [];
  let length = 0;
  try {
    while (true) {
      const chunk = await reader.read();
      if (chunk.done) break;
      if (chunk.value.byteLength > limit - length) {
        await reader.cancel().catch(() => {});
        throw new Error('Release response exceeds size limit');
      }
      chunks.push(chunk.value);
      length += chunk.value.byteLength;
    }
  } finally {
    reader.releaseLock();
  }
  const bytes = new Uint8Array(length);
  let offset = 0;
  for (const chunk of chunks) {
    bytes.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return bytes;
}

async function fetchManifest(url: string, asset: GitHubAsset, request: typeof fetch) {
  if (asset.size > manifestLimit) throw new Error('Oversized manifest');
  const options = { headers: requestHeaders, redirect: 'manual', signal: AbortSignal.timeout(4000) } as const;
  let response = await request(url, options);
  if ([301, 302, 303, 307, 308].includes(response.status)) {
    const location = response.headers.get('location') || '';
    await response.body?.cancel().catch(() => {});
    const target = new URL(location);
    if (!allowedCDNs.has(target.origin) || target.username || target.password) throw new Error('Unsafe asset redirect');
    response = await request(target, { ...options, redirect: 'manual' });
    if (response.status >= 300 && response.status < 400) {
      await response.body?.cancel().catch(() => {});
      throw new Error('Unexpected asset redirect');
    }
  }
  const bytes = await readLimited(response, manifestLimit);
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes));
  const hex = Array.from(digest, (byte) => byte.toString(16).padStart(2, '0')).join('');
  if (bytes.length !== asset.size || asset.digest !== `sha256:${hex}`) throw new Error('Manifest digest mismatch');

  const checksums = new Map<string, string>();
  for (const line of new TextDecoder('utf-8', { fatal: true }).decode(bytes).split(/\r?\n/)) {
    if (!line) continue;
    const entry = /^([a-f0-9]{64}) [ *]([A-Za-z0-9][A-Za-z0-9_.-]{0,199})$/i.exec(line);
    if (!entry || checksums.has(entry[2])) throw new Error('Invalid or duplicate checksum');
    checksums.set(entry[2], entry[1].toLowerCase());
  }
  return checksums;
}

export function versionForTag(tag: string) {
  return typeof tag === 'string' && /^v?\d{1,8}\.\d{1,8}\.\d{1,8}$/.test(tag) ? tag.replace(/^v/, '') : null;
}

export async function getRelease(owner: string, repo: string, request: typeof fetch = fetch) {
  const urls = getGitHubUrls(owner, repo);
  if (!urls) throw new Error('No release repository');
  // Use public endpoints only. The response is visible to anyone who visits the site.
  const metadata = await request(`https://api.github.com/repos/${owner}/${repo}/releases/latest`, {
    headers: { Accept: 'application/vnd.github+json', ...requestHeaders },
    redirect: 'manual',
    signal: AbortSignal.timeout(4000),
  });
  if (metadata.status >= 300 && metadata.status < 400) {
    await metadata.body?.cancel().catch(() => {});
    throw new Error('Unexpected metadata redirect');
  }
  const release = JSON.parse(new TextDecoder().decode(await readLimited(metadata, 512 * 1024)));
  const tag: string = release.tag_name;
  const version = versionForTag(tag);
  if (!version || release.draft !== false || release.prerelease !== false || !Array.isArray(release.assets)
      || release.html_url !== `${urls.releases}/tag/${tag}` || !Number.isFinite(Date.parse(release.published_at))) {
    throw new Error('Unexpected release metadata');
  }
  const assets: GitHubAsset[] = release.assets;
  const findAsset = (name: string) => {
    const matches = assets.filter((asset) => asset.name === name);
    const asset = matches[0];
    if (matches.length !== 1 || asset.state !== 'uploaded' || !Number.isSafeInteger(asset.size)
        || asset.size <= 0 || asset.browser_download_url !== urls.downloadAsset(tag, name)) return;
    return asset;
  };
  const manifest = findAsset('SHA256SUMS');
  if (!manifest) throw new Error('Missing SHA256SUMS');
  const checksums = await fetchManifest(urls.downloadAsset(tag, manifest.name), manifest, request);
  const artifacts = PLATFORM_ARTIFACTS.flatMap((platform) => platform.filenames.flatMap((pattern) => {
    const filename = pattern.replace('{version}', version);
    const asset = findAsset(filename);
    const sha256 = checksums.get(filename);
    if (!asset || !sha256 || asset.digest !== `sha256:${sha256}`) return [];
    const size = asset.size >= 1024 * 1024
      ? `${(asset.size / 1024 / 1024).toFixed(1)} MB`
      : `${(asset.size / 1024).toFixed(asset.size < 100 * 1024 ? 1 : 0)} KB`;
    return [{
      id: platform.id, filename, sha256, downloadUrl: urls.downloadAsset(tag, filename),
      size,
    }];
  }));
  if (!artifacts.length) throw new Error('No matching checksums');
  return {
    source: 'github', repo: { owner, name: repo, url: urls.repo, releasesUrl: urls.releases },
    release: { tag, publishedAt: release.published_at as string }, artifacts,
  };
}

export type Release = Awaited<ReturnType<typeof getRelease>>;
