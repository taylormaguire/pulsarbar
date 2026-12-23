import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { getRelease } from '../src/config/releases.ts';
import { parseChangelog } from '../src/config/changelog.ts';
import { getGitHubUrls } from '../src/config/site.ts';
import { securityHeadersForResponse } from '../src/config/securityHeaders.ts';

const owner = 'sample-org';
const repo = 'sample-app';
const url = 'https://github.com/sample-org/sample-app/releases';
const filename = 'PULSARBAR-1.2.3-windows-x64-setup.exe';
const portable = 'PULSARBAR-1.2.3-windows-x64-portable.zip';
const digest = 'a'.repeat(64);
const checksum = `${digest}  ${filename}\n`;

function fixture(manifest = checksum) {
  const asset = (name, hash = digest, size = 3000000) => ({
    name, state: 'uploaded', digest: `sha256:${hash}`, size,
    browser_download_url: `${url}/download/v1.2.3/${name}`,
  });
  const release = {
    tag_name: 'v1.2.3', draft: false, prerelease: false, published_at: '2026-01-01T00:00:00Z',
    html_url: `${url}/tag/v1.2.3`,
    assets: [asset(filename), asset('SHA256SUMS', createHash('sha256').update(manifest).digest('hex'), Buffer.byteLength(manifest))],
  };
  const requests = [];
  const request = async (target, options) => {
    requests.push({ url: target.toString(), options });
    if (requests.length === 1) return Response.json(release);
    if (requests.length === 2) return Response.redirect('https://release-assets.githubusercontent.com/github-production-release-asset/file');
    return new Response(manifest);
  };
  return { asset, release, requests, request };
}

test('only canonical repository slugs and release versions are accepted', async () => {
  for (const invalid of ['', 'unknown/other', '../admin', 'test@site', 'a;id', 'new\nline', '-unsafe']) {
    assert.equal(getGitHubUrls(invalid, repo), null);
    assert.equal(getGitHubUrls(owner, invalid), null);
  }
  const { requests, request } = fixture();
  await assert.rejects(getRelease('', repo, request));
  assert.equal(requests.length, 0);
  for (const properties of [{ draft: true }, { prerelease: true }, { tag_name: '../dev' }, { html_url: 'https://evil.invalid/' }]) {
    const sample = fixture();
    Object.assign(sample.release, properties);
    await assert.rejects(getRelease(owner, repo, sample.request));
    assert.equal(sample.requests.length, 1);
  }
});

test('allows matched release files, prefers the installer and includes the portable ZIP', async () => {
  const sample = fixture(`${checksum}${digest} *${portable}\r\n`);
  sample.release.assets.unshift(sample.asset(portable), sample.asset('unlisted.exe'));
  const result = await getRelease(owner, repo, sample.request);
  assert.deepEqual(result.artifacts.map((asset) => asset.filename), [filename, portable]);
  assert.equal(result.artifacts[0].sha256, digest);
  assert.equal(result.artifacts[0].downloadUrl, `${url}/download/v1.2.3/${filename}`);
  assert.deepEqual(sample.requests.map(({ options }) => options.redirect), ['manual', 'manual', 'manual']);
  for (const { options } of sample.requests) {
    const headers = new Headers(options.headers);
    assert.equal(headers.has('authorization'), false);
    assert.equal(headers.get('user-agent'), 'PulsarBar-Website');
  }
});

test('matches standalone CLI release binaries for macOS, Linux, and Windows', async () => {
  const cliFiles = ['pulsarbar-macos-universal', 'pulsarbar-linux-x64', 'pulsarbar-linux-arm64', 'pulsarbar-windows-x64.exe'];
  const manifest = cliFiles.map((file) => `${digest}  ${file}\n`).join('');
  const sample = fixture(manifest);
  sample.release.assets = [
    ...cliFiles.map((file) => sample.asset(file, digest, 4200000)),
    sample.asset('SHA256SUMS', createHash('sha256').update(manifest).digest('hex'), Buffer.byteLength(manifest)),
  ];
  const result = await getRelease(owner, repo, sample.request);
  assert.deepEqual(result.artifacts.map((asset) => [asset.id, asset.filename]), cliFiles.map((file) => ['cli', file]));
});

test('blocks missing, stale, tampered, duplicated and malformed digests', async () => {
  for (const invalid of ['', checksum + checksum, `${digest}  ../${filename}\n`, checksum.replaceAll('a', 'b'), 'invalid']) {
    await assert.rejects(getRelease(owner, repo, fixture(invalid).request));
  }
  for (const changed of [{ digest: undefined }, { digest: 'sha256:bad' }, { state: 'open' }, { size: 0 },
        { browser_download_url: 'javascript:alert(1)' }]) {
    for (const i of [0, 1]) {
      const sample = fixture();
      Object.assign(sample.release.assets[i], changed);
      await assert.rejects(getRelease(owner, repo, sample.request));
    }
  }
});

test('does not follow untrusted redirects or accept oversized input', async () => {
  for (const target of ['https://evil.invalid/', 'http://objects.githubusercontent.com/x',
        'https://objects.githubusercontent.com@evil.invalid/', 'https://objects.githubusercontent.com:8443/']) {
    const sample = fixture();
    let calls = 0;
    await assert.rejects(getRelease(owner, repo, async () => ++calls === 1 ? Response.json(sample.release) : Response.redirect(target)));
    assert.equal(calls, 2);
  }
  await assert.rejects(
    getRelease(owner, repo, async () => Response.redirect('https://api.github.com/other')),
    /Unexpected metadata redirect/,
  );
  {
    const sample = fixture();
    let calls = 0;
    await assert.rejects(
      getRelease(owner, repo, async () => {
        calls += 1;
        if (calls === 1) return Response.json(sample.release);
        if (calls === 2) return Response.redirect('https://release-assets.githubusercontent.com/github-production-release-asset/file');
        return Response.redirect('https://release-assets.githubusercontent.com/second-hop');
      }),
      /Unexpected asset redirect/,
    );
    assert.equal(calls, 3);
  }
  await assert.rejects(getRelease(owner, repo, async () => new Response('x'.repeat(524289))), /size limit/);
  const sample = fixture();
  sample.release.assets[1].size = 65537;
  await assert.rejects(getRelease(owner, repo, sample.request), /Oversized/);
  assert.equal(sample.requests.length, 1);
});

test('download markup contains no active fallback or HTML injection and the CSP forbids inline scripts', () => {
  const read = (file) => readFileSync(new URL(`../${file}`, import.meta.url), 'utf8');
  const dock = read('src/components/DownloadDock.astro');
  assert.doesNotMatch(dock, /innerHTML|fallbackSums|href=\{urls\.downloadAsset|[a-f0-9]{64}/);
  assert.match(dock, /aria-disabled="true"/);
  assert.doesNotMatch(read('src/pages/docs.astro'), /xattr|com\.apple\.quarantine/);
  const headers = read('public/_headers');
  for (const rule of ["script-src 'self';", "base-uri 'none'", "frame-ancestors 'none'", 'nosniff']) assert.ok(headers.includes(rule));
});

test('worker middleware, wrangler config, and security headers protect dynamic routes', () => {
  const read = (file) => readFileSync(new URL(`../${file}`, import.meta.url), 'utf8');
  const wrangler = JSON.parse(read('wrangler.jsonc'));
  assert.equal(wrangler.workers_dev, false);

  const middleware = read('src/middleware.ts');
  assert.match(middleware, /\/_image/);
  assert.match(middleware, /\/_server-islands/);
  assert.match(middleware, /\/__astro_image_transform/);
  assert.match(middleware, /decodeURIComponent/);

  const headers = read('public/_headers');
  assert.match(headers, /\/_astro\/\*\n\s+Cache-Control: public, max-age=31536000, immutable/);

  const secured = securityHeadersForResponse(new Headers({ 'Content-Type': 'application/json' }), { allowIndexing: false });
  assert.equal(secured.get('X-Frame-Options'), 'DENY');
  assert.equal(secured.get('X-Content-Type-Options'), 'nosniff');
  assert.equal(secured.get('Referrer-Policy'), 'no-referrer');
  assert.equal(secured.get('Cross-Origin-Opener-Policy'), 'same-origin');
  assert.equal(secured.get('Cross-Origin-Resource-Policy'), 'same-origin');
  assert.match(secured.get('Content-Security-Policy') || '', /frame-ancestors 'none'/);
  assert.match(secured.get('X-Robots-Tag') || '', /noindex/);
  assert.equal(secured.get('TDM-Reservation'), '1');
});

test('matches Raycast ZIP and VS Code VSIX assets with KB sizing and parses root CHANGELOG.md safely', async () => {
  const extFiles = [
    { id: 'raycast', name: 'PULSARBAR-1.2.3-raycast.zip', size: 176388, expectedSize: '172 KB' },
    { id: 'vscode', name: 'PULSARBAR-1.2.3-vscode.vsix', size: 9414, expectedSize: '9.2 KB' },
  ];
  const manifest = extFiles.map((f) => `${digest}  ${f.name}\n`).join('');
  const sample = fixture(manifest);
  sample.release.assets = [
    ...extFiles.map((f) => sample.asset(f.name, digest, f.size)),
    sample.asset('SHA256SUMS', createHash('sha256').update(manifest).digest('hex'), Buffer.byteLength(manifest)),
  ];
  const result = await getRelease(owner, repo, sample.request);
  assert.deepEqual(
    result.artifacts.map((a) => [a.id, a.filename, a.size]),
    extFiles.map((f) => [f.id, f.name, f.expectedSize]),
  );

  const rawMd = readFileSync(new URL('../../CHANGELOG.md', import.meta.url), 'utf8');
  const parsed = parseChangelog(rawMd, 'https://github.com/taylormaguire/pulsarbar');
  assert.ok(parsed.length >= 4);
  assert.equal(parsed[0].tag, 'v0.6.1');
  assert.ok(parsed[0].sections.some((s) => s.heading === 'Fixed'));
  const v060 = parsed.find((entry) => entry.tag === 'v0.6.0');
  assert.ok(v060);
  assert.ok(v060.sections.some((s) => s.heading === 'Added'));
  assert.ok(v060.sections.some((s) => s.heading === 'Security'));

  // Rejects javascript: links in changelog parsing.
  const hostile = parseChangelog('## [0.1.0] - 2026-01-01\n### Added\n- [click](javascript:alert(1))\n', 'https://github.com/a/b');
  assert.equal(hostile[0].sections[0].items[0].tokens[0].kind, 'text');
});
