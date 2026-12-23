import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { desktop, outputDirectory, readArtifact, stagingDirectory, version, writeArtifact, writeChecksums } from './checksums.mjs';
import { loaderFor, packageWindowsZip, replacePortableFolder, verifyWindowsFile, windowsOptions } from './windows-release.mjs';

const options = windowsOptions(process.argv.slice(2));
const { signed, target, release, buildEnv, config } = options;
execFileSync('cargo', [
  'build', '--manifest-path', path.join(desktop, 'src-tauri/Cargo.toml'),
  '--target', target, '--release', '--locked',
], { cwd: desktop, stdio: 'inherit', env: buildEnv });

const out = outputDirectory(signed);
const staging = stagingDirectory();
const stage = fs.mkdtempSync(path.join(staging, '.portable-'));
try {
  const folder = path.join(stage, 'windows-portable');
  fs.mkdirSync(folder);
  const payload = path.join(folder, 'PULSARBAR.exe');
  writeArtifact(payload, readArtifact(path.join(release, 'ai-bar-desktop.exe')), 0o755);
  if (signed) verifyWindowsFile(payload, config, { sign: true });
  const loader = loaderFor(options);
  const names = ['PULSARBAR.exe'];
  if (loader) {
    writeArtifact(path.join(folder, 'WebView2Loader.dll'), loader);
    names.push('WebView2Loader.dll');
  }
  const zip = `PULSARBAR-${version}-windows-x64-portable.zip`;
  packageWindowsZip(folder, path.join(stage, zip), names);
  replacePortableFolder(folder, path.join(staging, 'windows-portable'), path.join(stage, 'previous'));
  fs.renameSync(path.join(stage, zip), path.join(out, zip));
  writeChecksums(out);
  console.log(signed ? 'Verified signed portable app:' : 'Local portable app:', path.join(out, zip));
} finally {
  fs.rmSync(stage, { recursive: true, force: true });
}
