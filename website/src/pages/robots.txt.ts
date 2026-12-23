import type { APIRoute } from 'astro';
import { SITE_CONFIG } from '../config/site';

export const prerender = true;

const BLOCKED_AI_AND_SEARCH_BOTS = [
  // OpenAI
  'GPTBot',
  'OAI-SearchBot',
  'ChatGPT-User',
  // Anthropic
  'ClaudeBot',
  'Claude-Web',
  'Claude-SearchBot',
  'Claude-User',
  'anthropic-ai',
  // Google & Gemini
  'Googlebot',
  'Google-Extended',
  'GoogleOther',
  'Google-CloudVertexBot',
  // Perplexity
  'PerplexityBot',
  'Perplexity-User',
  // xAI / Grok
  'GrokBot',
  'xAI-Grok',
  // Apple
  'Applebot',
  'Applebot-Extended',
  // Meta
  'Meta-ExternalAgent',
  'Meta-ExternalFetcher',
  'FacebookBot',
  // Microsoft / Bing / DuckDuckGo
  'bingbot',
  'DuckDuckBot',
  'DuckAssistBot',
  // Amazon, Cohere, Mistral, You, Diffbot, Common Crawl, Scrapers
  'Amazonbot',
  'cohere-ai',
  'cohere-training-data-crawler',
  'MistralAI-User',
  'YouBot',
  'Diffbot',
  'CCBot',
  'Bytespider',
  'AI2Bot',
  'Ai2Bot-Dolma',
  'Timpibot',
  'omgili',
  'omgilibot',
  'Webzio-Extended',
  'Scrapy',
  'PetalBot',
  'Baiduspider',
  'YandexBot',
];

export const GET: APIRoute = ({ site }) => {
  const base = site ?? new URL('https://pulsarbar.dev');

  if (!SITE_CONFIG.seo.allowIndexing) {
    const botRules = BLOCKED_AI_AND_SEARCH_BOTS.map((bot) => `User-agent: ${bot}\nDisallow: /`).join('\n\n');
    const body = `# Pre-launch hold: crawling, search indexing, and AI agent ingestion are temporarily disabled.
User-agent: *
Content-Signal: ai-train=no, search=no, ai-input=no
Disallow: /

${botRules}
`;

    return new Response(body, {
      headers: {
        'Content-Type': 'text/plain; charset=utf-8',
      },
    });
  }

  const sitemapUrl = new URL('/sitemap.xml', base).toString();
  const body = `User-agent: *
Allow: /
Disallow: /api/

Sitemap: ${sitemapUrl}
`;

  return new Response(body, {
    headers: {
      'Content-Type': 'text/plain; charset=utf-8',
    },
  });
};
