import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { desktop, readArtifact, sha256 } from './checksums.mjs';

const gnu = 'x86_64-pc-windows-gnu';
const msvc = 'x86_64-pc-windows-msvc';

// Distribution uses a certificate with a private key in CurrentUser\\My. Never
// accept keys or passwords as command line arguments or package build inputs.
export function windowsOptions(args, env = process.env, platform = process.platform) {
  if (args.length > 1 || (args.length && !['--local', '--distribution'].includes(args[0]))) {
    throw new Error('Expected --local or --distribution.');
  }
  const signed = args[0] === '--distribution';
  const target = env.PULSARBAR_WINDOWS_TARGET || (platform === 'win32' ? msvc : gnu);
  if (![msvc, gnu].includes(target)) throw new Error('Expected an x64 Windows target.');
  const thumbprint = env.PULSARBAR_WINDOWS_CERT_THUMBPRINT?.toUpperCase();
  if (signed) {
    if (platform !== 'win32' || target !== msvc) throw new Error('Distribution requires a native Windows MSVC build.');
    if (!/^[A-F0-9]{40}$/.test(thumbprint ?? '')) {
      throw new Error('Set PULSARBAR_WINDOWS_CERT_THUMBPRINT to your Windows code signing certificate thumbprint.');
    }
  }
  const config = { allowDowngrades: false };
  if (signed) Object.assign(config, {
    certificateThumbprint: thumbprint, digestAlgorithm: 'sha256',
    // DigiCert's published RFC 3161 endpoint accepts a digest only. Windows
    // verifies the signed timestamp and the signer before any file is staged.
    timestampUrl: 'https://timestamp.digicert.com', tsp: true,
  });
  const targetDir = path.join(desktop, 'src-tauri/target');
  const buildEnv = { ...env, CARGO_TARGET_DIR: targetDir };
  if (target === gnu) buildEnv.CARGO_TARGET_X86_64_PC_WINDOWS_GNU_LINKER ||= 'x86_64-w64-mingw32-gcc';
  return { signed, target, config, buildEnv, release: path.join(targetDir, target, 'release') };
}

// SHA-256 of x64/WebView2Loader.dll from the Cargo.lock-verified
// webview2-com-sys 0.39.1 crate. Review this pin when upgrading the crate.
export function verifiedLoader(bytes) {
  if (sha256(bytes) !== '86545b66cdb0603bc26b626fb9ad610cb6e71f28d468f5ea66df23b03dda96d5') {
    throw new Error('Unexpected WebView2 loader. Check the locked crate and x64 DLL digest.');
  }
  return bytes;
}

export function loaderFor({ target, release }) {
  // The MSVC build statically links the loader.
  if (target === msvc) return null;
  return verifiedLoader(readArtifact(path.join(release, 'WebView2Loader.dll')));
}

export function verifyWindowsFile(file, config, { sign = false } = {}) {
  const systemRoot = process.env.SystemRoot;
  if (!systemRoot) throw new Error('Missing SystemRoot environment variable.');
  const powershell = path.join(systemRoot, 'System32/WindowsPowerShell/v1.0/powershell.exe');
  const script = `
    $ErrorActionPreference = 'Stop'
    $file = $env:PULSARBAR_SIGN_FILE
    $thumbprint = $env:PULSARBAR_SIGN_THUMBPRINT
    if ($env:PULSARBAR_SIGN_ACTION -eq 'sign') {
      $sdk = (Get-ItemProperty 'HKLM:\\SOFTWARE\\Microsoft\\Windows Kits\\Installed Roots').KitsRoot10
      $tool = Get-ChildItem -LiteralPath (Join-Path $sdk 'bin') -Directory |
        Where-Object { $_.Name -match '^10\\.0\\.\\d+\\.\\d+$' } |
        Sort-Object { [version]$_.Name } -Descending |
        ForEach-Object { Join-Path $_.FullName 'x64\\signtool.exe' } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
      if (!$tool) { throw 'Install the Windows SDK x64 signing tools.' }
      & $tool sign /sha1 $thumbprint /fd SHA256 /tr $env:PULSARBAR_SIGN_TIMESTAMP /td SHA256 $file
      if ($LASTEXITCODE -ne 0) { throw 'SignTool could not sign the application.' }
    }
    $result = Get-AuthenticodeSignature -LiteralPath $file
    if ($result.Status -ne 'Valid' -or $result.SignatureType -ne 'Authenticode' -or
        !$result.TimeStamperCertificate -or $result.SignerCertificate.Thumbprint -ne $thumbprint) {
      throw 'Missing, invalid, untimestamped or unexpected Authenticode signature.'
    }
  `;
  execFileSync(powershell, ['-NoProfile', '-NonInteractive', '-Command', script], {
    stdio: 'inherit', env: {
      ...process.env, PULSARBAR_SIGN_ACTION: sign ? 'sign' : 'verify', PULSARBAR_SIGN_FILE: file,
      PULSARBAR_SIGN_THUMBPRINT: config.certificateThumbprint, PULSARBAR_SIGN_TIMESTAMP: config.timestampUrl,
    },
  });
}

export function packageWindowsZip(directory, archive, names) {
  if (process.platform === 'win32') {
    const systemRoot = process.env.SystemRoot;
    if (!systemRoot) throw new Error('Missing SystemRoot environment variable.');
    execFileSync(path.join(systemRoot, 'System32/tar.exe'), ['-a', '-cf', archive, '-C', directory, ...names]);
  } else {
    execFileSync('zip', ['-q', '-X', archive, ...names], { cwd: directory });
  }
}

// Refuse to delete unrelated files if a user has put anything in the published folder.
export function replacePortableFolder(fresh, destination, backup) {
  const previous = fs.lstatSync(destination, { throwIfNoEntry: false });
  if (previous) {
    if (!previous.isDirectory() || fs.readdirSync(destination).some(name =>
      !['WebView2Loader.dll', 'PULSARBAR.exe', '.DS_Store'].includes(name))) {
      throw new Error('Move unexpected files out of windows-portable before rebuilding.');
    }
    fs.renameSync(destination, backup);
  }
  try {
    fs.renameSync(fresh, destination);
  } catch (error) {
    if (previous) fs.renameSync(backup, destination);
    throw error;
  }
}
