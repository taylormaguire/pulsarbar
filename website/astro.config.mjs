import { defineConfig } from 'astro/config';
import cloudflare from '@astrojs/cloudflare';

export default defineConfig({
  site: 'https://pulsarbar.dev',
  session: false,
  adapter: cloudflare({
    imageService: 'passthrough',
    prerenderEnvironment: 'node',
  }),
  build: {
    inlineStylesheets: 'never',
  },
  // Keep executable modules external so production CSP can forbid inline scripts.
  vite: { build: { assetsInlineLimit: 0 } },
  security: {
    checkOrigin: true,
  },
});
