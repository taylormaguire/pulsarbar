import { defineMiddleware } from 'astro:middleware';
import { securityHeadersForResponse } from './config/securityHeaders';

function normalizePathname(raw: string): string {
  let decoded = raw;
  for (let i = 0; i < 3; i++) {
    try {
      const next = decodeURIComponent(decoded);
      if (next === decoded) break;
      decoded = next;
    } catch {
      // Leave malformed percent sequences as-is; they will still be checked below.
      break;
    }
  }
  return decoded.replace(/\/{2,}/g, '/').replace(/\/+$/, '') || '/';
}

export const onRequest = defineMiddleware(async (context, next) => {
  const pathname = normalizePathname(context.url.pathname);
  const normalized = pathname.toLowerCase();
  // Disable unused internal passthrough endpoints so unhardened image/island
  // handlers cannot bypass site CSP or security headers.
  if (
    normalized === '/_image'
    || normalized.startsWith('/_image/')
    || normalized === '/_server-islands'
    || normalized.startsWith('/_server-islands/')
    || normalized === '/__astro_image_transform'
    || normalized.startsWith('/__astro_image_transform/')
  ) {
    const headers = securityHeadersForResponse(new Headers({
      'Content-Type': 'text/plain; charset=utf-8',
      'Cache-Control': 'no-store',
    }));
    return new Response('Not Found', { status: 404, headers });
  }

  const response = await next();
  const contentType = response.headers.get('Content-Type') || '';
  const headers = securityHeadersForResponse(response.headers, {
    isHtml: contentType.includes('text/html'),
  });
  return new Response(response.body, {
    status: response.status,
    statusText: response.statusText,
    headers,
  });
});
