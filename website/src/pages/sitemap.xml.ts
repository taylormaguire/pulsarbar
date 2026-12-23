import type { APIRoute } from 'astro';
import { SITE_CONFIG } from '../config/site';

export const prerender = false;

const PAGES = [
  { path: '/', changefreq: 'weekly', priority: '1.0' },
  { path: '/docs/', changefreq: 'weekly', priority: '0.9' },
  { path: '/changelog/', changefreq: 'weekly', priority: '0.8' },
];

export const GET: APIRoute = ({ site }) => {
  if (!SITE_CONFIG.seo.allowIndexing) {
    return new Response('Not Found', {
      status: 404,
      headers: {
        'Content-Type': 'text/plain; charset=utf-8',
        'Cache-Control': 'no-store',
        'X-Robots-Tag': 'noindex, nofollow, noarchive, nosnippet, noai, noimageai',
        'TDM-Reservation': '1',
        'X-Content-Type-Options': 'nosniff',
        'Referrer-Policy': 'no-referrer',
        'Strict-Transport-Security': 'max-age=31536000; includeSubDomains',
      },
    });
  }

  const base = site ?? new URL('https://pulsarbar.dev');
  const lastmod = new Date().toISOString().split('T')[0];

  const urls = PAGES.map(
    (p) => `  <url>
    <loc>${new URL(p.path, base).toString()}</loc>
    <lastmod>${lastmod}</lastmod>
    <changefreq>${p.changefreq}</changefreq>
    <priority>${p.priority}</priority>
  </url>`,
  ).join('\n');

  const xml = `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${urls}
</urlset>
`;

  return new Response(xml, {
    headers: {
      'Content-Type': 'application/xml; charset=utf-8',
      'Cache-Control': 'public, max-age=3600',
      'X-Content-Type-Options': 'nosniff',
      'Referrer-Policy': 'no-referrer',
      'Strict-Transport-Security': 'max-age=31536000; includeSubDomains',
    },
  });
};
