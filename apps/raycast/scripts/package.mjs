import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { version, writeChecksums } from '../../desktop/scripts/checksums.mjs';

const raycastDir = path.resolve(import.meta.dirname, '..');
const repoRoot = path.resolve(raycastDir, '../..');
const stagingOut = path.join(repoRoot, 'dist/raycast');
const distsDir = path.join(repoRoot, 'dists');

fs.mkdirSync(stagingOut, { recursive: true });
fs.mkdirSync(distsDir, { recursive: true });

// Build into ignored staging dir (and keep ~/.config/raycast installable via npm run build).
execFileSync(
  process.platform === 'win32' ? 'npm.cmd' : 'npm',
  ['run', 'build', '--', '-o', stagingOut],
  { cwd: raycastDir, stdio: 'inherit' },
);

const stage = fs.mkdtempSync(path.join(repoRoot, 'dist/.raycast-pkg-'));
try {
  const pkgRoot = path.join(stage, 'pulsarbar');
  fs.mkdirSync(pkgRoot, { recursive: true });
  for (const rel of ['package.json', 'plugin.json', 'dashboard.js', 'copy-weekly-digest.js', 'assets', 'widgets']) {
    const src = path.join(stagingOut, rel);
    if (!fs.existsSync(src)) {
      throw new Error(`Missing built Raycast entry: ${rel}`);
    }
    fs.cpSync(src, path.join(pkgRoot, rel), {
      recursive: true,
      filter: (p) => !p.endsWith('.map') && path.basename(p) !== '.DS_Store',
    });
  }
  const zipName = `PULSARBAR-${version}-raycast.zip`;
  const tempZip = path.join(stage, zipName);
  execFileSync('zip', ['-q', '-r', '-X', tempZip, 'pulsarbar'], { cwd: stage });
  fs.renameSync(tempZip, path.join(distsDir, zipName));
  writeChecksums(distsDir);
  console.log('Packaged Raycast bundle:', path.join(distsDir, zipName));
} finally {
  fs.rmSync(stage, { recursive: true, force: true });
}
