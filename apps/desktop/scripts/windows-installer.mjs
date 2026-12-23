import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { desktop, outputDirectory, readArtifact, version, writeArtifact, writeChecksums } from './checksums.mjs';
import { loaderFor, verifyWindowsFile, windowsOptions } from './windows-release.mjs';

const options = windowsOptions(process.argv.slice(2));
const { signed, target, release, buildEnv, config } = options;
const source = path.join(release, 'bundle/nsis', `PULSARBAR_${version}_x64-setup.exe`);
// A successful build must have produced a new installer, even with a warm Cargo cache.
fs.rmSync(source, { force: true });
execFileSync(process.execPath, [
  path.join(desktop, 'node_modules/@tauri-apps/cli/tauri.js'),
  'build', '--target', target, '--bundles', 'nsis', '--ci',
  '--config', JSON.stringify({ bundle: { windows: config } }), '--', '--locked',
], { cwd: desktop, env: buildEnv, stdio: 'inherit' });
loaderFor(options);
if (signed) {
  verifyWindowsFile(path.join(release, 'ai-bar-desktop.exe'), config);
  verifyWindowsFile(source, config);
}
const output = outputDirectory(signed);
const destination = path.join(output, `PULSARBAR-${version}-windows-x64-setup.exe`);
writeArtifact(destination, readArtifact(source));
writeChecksums(output);
console.log(signed ? 'Verified Authenticode signature:' : 'Unsigned local installer:', destination);
