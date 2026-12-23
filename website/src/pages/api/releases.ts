import type { APIRoute } from 'astro';
import { env } from 'cloudflare:workers';
import { getRelease, type Release } from '../../config/releases';
import { getGitHubUrls, SITE_CONFIG } from '../../config/site';

export const prerender = false;

const CANONICAL_CACHE_ORIGIN = 'https://pulsarbar.dev';
const inFlight = new Map<string, Promise<Release>>();

const headers = {
  'Content-Type': 'application/json; charset=utf-8',
  'X-Content-Type-Options': 'nosniff',
  'X-Frame-Options': 'DENY',
  'Content-Security-Policy': "default-src 'none'; frame-ancestors 'none'; base-uri 'none'",
  'Referrer-Policy': 'no-referrer',
  'Cross-Origin-Opener-Policy': 'same-origin',
  'Cross-Origin-Resource-Policy': 'same-origin',
  'Permissions-Policy': 'camera=(), microphone=(), geolocation=(), payment=(), usb=(), browsing-topics=()',
  'Strict-Transport-Security': 'max-age=31536000; includeSubDomains',
  'X-Robots-Tag': SITE_CONFIG.seo.allowIndexing
    ? 'noindex, nofollow'
    : 'noindex, nofollow, noarchive, nosnippet, noai, noimageai',
  ...(!SITE_CONFIG.seo.allowIndexing ? { 'TDM-Reservation': '1' } : {}),
};

function unavailable(cacheControl = 'no-store') {
  return Response.json({ source: 'unavailable', artifacts: [] }, {
    status: 503, headers: { ...headers, 'Cache-Control': cacheControl },
  });
}

export const GET: APIRoute = async () => {
  const owner = env.GITHUB_OWNER?.trim() || SITE_CONFIG.github.owner;
  const repo = env.GITHUB_REPO?.trim() || SITE_CONFIG.github.repo;
  if (!getGitHubUrls(owner, repo)) return unavailable('public, max-age=60, s-maxage=300');

  const repoKey = `${owner}/${repo}`;
  // Anchor cache keys to a fixed canonical origin so apex and www share edge cache.
  const key = new Request(`${CANONICAL_CACHE_ORIGIN}/api/releases?policy=2&repo=${encodeURIComponent(repoKey)}`);
  const negativeKey = new Request(`${CANONICAL_CACHE_ORIGIN}/api/releases?policy=2&error=1&repo=${encodeURIComponent(repoKey)}`);
  const cache = (globalThis.caches as CacheStorage & { default?: Cache })?.default;
  const cached = await cache?.match(key).catch(() => undefined);
  if (cached) return cached;
  const negativeCached = await cache?.match(negativeKey).catch(() => undefined);
  if (negativeCached) return negativeCached;
  try {
    let pending = inFlight.get(repoKey);
    if (!pending) {
      pending = getRelease(owner, repo).finally(() => inFlight.delete(repoKey));
      inFlight.set(repoKey, pending);
    }
    const payload = await pending;
    const response = Response.json(payload, {
      headers: { ...headers, 'Cache-Control': 'public, max-age=60, s-maxage=300, must-revalidate' },
    });
    await cache?.put(key, response.clone()).catch(() => undefined);
    return response;
  } catch {
    // Briefly cache upstream errors so burst traffic cannot exhaust GitHub API limits.
    const failure = unavailable('public, max-age=30, s-maxage=60');
    await cache?.put(negativeKey, failure.clone()).catch(() => undefined);
    return failure;
  }
};
