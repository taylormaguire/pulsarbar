import fs from 'node:fs';
import path from 'node:path';
import { createHash, randomUUID } from 'node:crypto';
import { pathToFileURL } from 'node:url';

export const desktop = path.resolve(import.meta.dirname, '..');
export const version = JSON.parse(fs.readFileSync(path.join(desktop, 'package.json'), 'utf8')).version;
if (!/^\d{1,8}\.\d{1,8}\.\d{1,8}$/.test(version) ||
    version !== JSON.parse(fs.readFileSync(path.join(desktop, 'src-tauri/tauri.conf.json'), 'utf8')).version) {
  throw new Error('Desktop and Tauri release versions must match.');
}

export const artifacts = [
  `PULSARBAR-${version}-macos-arm64.dmg`,
  `PULSARBAR-${version}-omarchy-x86_64.pkg.tar.zst`,
  `PULSARBAR-${version}-ubuntu-amd64.deb`,
  `PULSARBAR-${version}-windows-x64-portable.zip`,
  `PULSARBAR-${version}-windows-x64-setup.exe`,
  'ai-bar-linux-x64',
  'pulsarbar-macos-universal',
  'pulsarbar-linux-x64',
  'pulsarbar-linux-arm64',
  'pulsarbar-windows-x64.exe',
  `PULSARBAR-${version}-raycast.zip`,
  `PULSARBAR-${version}-vscode.vsix`,
];

export function outputDirectory(signed = false) {
  const root = path.resolve(desktop, '../../dists');
  const output = signed ? path.join(root, 'release') : root;
  for (const directory of [root, output]) {
    fs.mkdirSync(directory, { recursive: true });
    if (!fs.lstatSync(directory).isDirectory()) throw new Error('Unsafe build directory.');
  }
  return output;
}

export function stagingDirectory() {
  const root = path.resolve(desktop, '../../dist');
  fs.mkdirSync(root, { recursive: true });
  if (!fs.lstatSync(root).isDirectory()) throw new Error('Unsafe staging directory.');
  return root;
}

function openArtifact(file) {
  const flags = fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0);
  let fd;
  try {
    fd = fs.openSync(file, flags);
  } catch {
    throw new Error(`Invalid release artifact: ${path.basename(file)}`);
  }
  const info = fs.fstatSync(fd);
  if (!info.isFile() || !info.size || info.size > 512 * 1024 * 1024) {
    fs.closeSync(fd);
    throw new Error(`Invalid release artifact: ${path.basename(file)}`);
  }
  return { fd, info };
}

export function readArtifact(file) {
  const { fd, info } = openArtifact(file);
  try {
    const buf = Buffer.allocUnsafe(info.size);
    let offset = 0;
    while (offset < info.size) {
      const read = fs.readSync(fd, buf, offset, info.size - offset, null);
      if (read <= 0) break;
      offset += read;
    }
    return offset === info.size ? buf : buf.subarray(0, offset);
  } finally {
    fs.closeSync(fd);
  }
}

function hashArtifact(file) {
  const { fd } = openArtifact(file);
  try {
    const hash = createHash('sha256');
    const chunk = Buffer.allocUnsafe(64 * 1024);
    let total = 0;
    while (true) {
      const read = fs.readSync(fd, chunk, 0, chunk.length, null);
      if (read <= 0) break;
      total += read;
      if (total > 512 * 1024 * 1024) throw new Error(`Invalid release artifact: ${path.basename(file)}`);
      hash.update(chunk.subarray(0, read));
    }
    if (!total) throw new Error(`Invalid release artifact: ${path.basename(file)}`);
    return hash.digest('hex');
  } finally {
    fs.closeSync(fd);
  }
}

export function writeArtifact(file, data, mode = 0o644) {
  const temp = file + '.' + randomUUID() + '.tmp';
  try {
    fs.writeFileSync(temp, data, { mode, flag: 'wx' });
    fs.renameSync(temp, file);
  } finally {
    fs.rmSync(temp, { force: true });
  }
}

export function sha256(bytes) {
  return createHash('sha256').update(bytes).digest('hex');
}

export function checksums(directory) {
  if (!fs.lstatSync(directory).isDirectory()) throw new Error('Unsafe release directory.');
  const present = new Set(fs.readdirSync(directory));
  const names = artifacts.filter(name => present.has(name));
  if (!names.length) throw new Error('No current PULSARBAR release files found.');
  return names.map(name => hashArtifact(path.join(directory, name)) + '  ' + name + '\n').join('');
}

export function writeChecksums(directory) {
  writeArtifact(path.join(directory, 'SHA256SUMS'), checksums(directory));
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  if (process.argv.length !== 3) throw new Error('Usage: node scripts/checksums.mjs <staging-directory>');
  writeChecksums(path.resolve(process.argv[2]));
}
