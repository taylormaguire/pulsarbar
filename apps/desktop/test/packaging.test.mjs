import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { artifacts, checksums, desktop, sha256, version, writeArtifact, writeChecksums } from '../scripts/checksums.mjs';
import { loaderFor, packageWindowsZip, replacePortableFolder, verifiedLoader, windowsOptions } from '../scripts/windows-release.mjs';

function temporaryDirectory(t) {
  const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'pulsarbar-test-'));
  t.after(() => fs.rmSync(temp, { recursive: true, force: true }));
  return temp;
}

test('only canonical current-version filenames and the standalone Linux executable are listed', t => {
  const folder = temporaryDirectory(t);
  fs.writeFileSync(path.join(folder, 'PULSARBAR-9.9.9-windows-x64-setup.exe'), 'stale');
  fs.writeFileSync(path.join(folder, 'extra.exe'), 'unexpected');
  assert.throws(() => writeChecksums(folder), /No current/);
  for (const name of artifacts) fs.writeFileSync(path.join(folder, name), name);
  writeChecksums(folder);
  const content = fs.readFileSync(path.join(folder, 'SHA256SUMS'), 'utf8');
  assert.equal(content, artifacts.map(name => sha256(name) + '  ' + name + '\n').join(''));
  assert.ok(content.includes('  ai-bar-linux-x64\n'));
  assert.ok(content.includes(`  PULSARBAR-${version}-macos-arm64.dmg\n`));
  assert.ok(content.includes(`  PULSARBAR-${version}-windows-x64-portable.zip\n`));
  assert.ok(content.includes(`  PULSARBAR-${version}-windows-x64-setup.exe\n`));
  assert.ok(content.includes(`  PULSARBAR-${version}-ubuntu-amd64.deb\n`));
  assert.ok(content.includes(`  PULSARBAR-${version}-omarchy-x86_64.pkg.tar.zst\n`));
  assert.equal(content, checksums(folder));
});

test('empty or non-regular release files block manifest generation', t => {
  const dir = temporaryDirectory(t);
  const file = path.join(dir, artifacts[0]);
  fs.writeFileSync(file, '');
  assert.throws(() => writeChecksums(dir), /Invalid release/);
  fs.unlinkSync(file);
  fs.mkdirSync(file);
  assert.throws(() => writeChecksums(dir), /Invalid release/);
  assert.equal(fs.existsSync(path.join(dir, 'SHA256SUMS')), false);
});

test('checksums reject symlinks and replacement never follows the existing destination', {skip:process.platform === 'win32'}, t => {
  const dir = temporaryDirectory(t);
  const file = path.join(dir, artifacts[0]);
  const victim = path.join(dir, 'original');
  fs.writeFileSync(victim, 'original');
  fs.symlinkSync(victim, file);
  assert.throws(() => writeChecksums(dir), /Invalid release/);
  writeArtifact(file, 'updated');
  assert.equal(fs.readFileSync(victim, 'utf8'), 'original');
  assert.equal(fs.readFileSync(file, 'utf8'), 'updated');
});

test('only explicit native Windows distribution uses a fixed identity and timestamped SHA-256', () => {
  const thumbprint = '1a'.repeat(20);
  const env = { PULSARBAR_WINDOWS_CERT_THUMBPRINT: thumbprint };
  const local = windowsOptions([], env, 'darwin');
  assert.equal(local.signed, false);
  assert.equal(local.config.certificateThumbprint, undefined);
  assert.equal(local.config.allowDowngrades, false);
  const args = ['--distribution'];
  assert.throws(() => windowsOptions(['--distrbution'], env, 'win32'), /Expected/);
  assert.throws(() => windowsOptions(args, {}, 'win32'), /THUMBPRINT/);
  assert.throws(() => windowsOptions(args, { PULSARBAR_WINDOWS_CERT_THUMBPRINT: '../key' }, 'win32'), /THUMBPRINT/);
  assert.throws(() => windowsOptions(args, env, 'darwin'), /native Windows/);
  assert.throws(() => windowsOptions([], { PULSARBAR_WINDOWS_TARGET: '../target' }, 'win32'), /x64 Windows/);
  const native = windowsOptions(args, env, 'win32');
  assert.equal(native.config.certificateThumbprint, thumbprint.toUpperCase());
  assert.equal(native.config.digestAlgorithm, 'sha256');
  assert.equal(native.config.timestampUrl, 'https://timestamp.digicert.com');
  assert.equal(native.config.tsp, true);
  assert.equal(loaderFor(native), null);
});

test('distribution entry points fail before invoking a compiler without an identity', () => {
  for (const name of ['windows-portable.mjs', 'windows-installer.mjs']) {
    const result = spawnSync(process.execPath, [path.join(desktop, 'scripts', name), '--distribution'], {
      env: { ...process.env, PULSARBAR_WINDOWS_CERT_THUMBPRINT: '', PULSARBAR_WINDOWS_TARGET: '' },
      encoding: 'utf8',
    });
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /native Windows|THUMBPRINT/);
  }
});

test('WebView2 loader substitution and an untrusted stale portable folder block packaging', t => {
  assert.throws(() => verifiedLoader(Buffer.from('MZtampered')), /Unexpected WebView2/);
  const dir = temporaryDirectory(t);
  const fresh = path.join(dir, 'new');
  const old = path.join(dir, 'old');
  const backup = path.join(dir, 'backup');
  fs.mkdirSync(fresh);
  fs.mkdirSync(old);
  const unexpected = path.join(old, 'extra.dll');
  fs.writeFileSync(unexpected, 'stale');
  assert.throws(() => replacePortableFolder(fresh, old, backup), /unexpected files/);
  assert.equal(fs.readFileSync(unexpected, 'utf8'), 'stale');
  fs.unlinkSync(unexpected);
  fs.writeFileSync(path.join(old, 'WebView2Loader.dll'), 'stale');
  fs.writeFileSync(path.join(fresh, 'PULSARBAR.exe'), 'new');
  replacePortableFolder(fresh, old, backup);
  assert.deepEqual(fs.readdirSync(old), ['PULSARBAR.exe']);
});

test('portable archive contains only deliberately selected files', t => {
  const dir = temporaryDirectory(t);
  const archive = path.join(dir, 'portable.zip');
  fs.writeFileSync(path.join(dir, 'PULSARBAR.exe'), 'fixture');
  fs.writeFileSync(path.join(dir, 'extra.dll'), 'must not be archived');
  packageWindowsZip(dir, archive, ['PULSARBAR.exe']);
  const bytes = fs.readFileSync(archive);
  assert.ok(bytes.includes(Buffer.from('PULSARBAR.exe')));
  assert.ok(!bytes.includes(Buffer.from('extra.dll')));
});
