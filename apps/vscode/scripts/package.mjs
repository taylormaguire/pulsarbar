import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { writeChecksums } from '../../desktop/scripts/checksums.mjs';

const vscodeDir = path.resolve(import.meta.dirname, '..');
const repoRoot = path.resolve(vscodeDir, '../..');
const distsDir = path.join(repoRoot, 'dists');
const stagingRoot = path.join(repoRoot, 'dist');
const pkg = JSON.parse(fs.readFileSync(path.join(vscodeDir, 'package.json'), 'utf8'));

function xmlEscape(value) {
  return String(value)
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');
}

fs.mkdirSync(distsDir, { recursive: true });
fs.mkdirSync(stagingRoot, { recursive: true });

const stage = fs.mkdtempSync(path.join(stagingRoot, '.vscode-pkg-'));
try {
  const extDir = path.join(stage, 'extension');
  fs.mkdirSync(path.join(extDir, 'src'), { recursive: true });

  for (const rel of ['package.json', 'README.md', 'src/extension.js', 'src/snapshot.js']) {
    fs.copyFileSync(path.join(vscodeDir, rel), path.join(extDir, rel));
  }
  fs.copyFileSync(path.join(repoRoot, 'LICENSE'), path.join(extDir, 'LICENSE'));

  const contentTypes = `<?xml version="1.0" encoding="utf-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension=".json" ContentType="application/json"/>
  <Default Extension=".js" ContentType="application/javascript"/>
  <Default Extension=".md" ContentType="text/markdown"/>
  <Default Extension=".vsixmanifest" ContentType="text/xml"/>
</Types>
`;

  const manifest = `<?xml version="1.0" encoding="utf-8"?>
<PackageManifest Version="2.0.0" xmlns="http://schemas.microsoft.com/developer/vsx-schema/2011" xmlns:d="http://schemas.microsoft.com/developer/vsx-schema-design/2011">
  <Metadata>
    <Identity Language="en-US" Id="${xmlEscape(pkg.name)}" Version="${xmlEscape(pkg.version)}" Publisher="${xmlEscape(pkg.publisher)}"/>
    <DisplayName>${xmlEscape(pkg.displayName)}</DisplayName>
    <Description xml:space="preserve">${xmlEscape(pkg.description)}</Description>
    <Categories>${xmlEscape((pkg.categories || ['Other']).join(','))}</Categories>
    <Tags>${xmlEscape((pkg.keywords || []).join(','))}</Tags>
    <License>extension/LICENSE</License>
    <Properties>
      <Property Id="Microsoft.VisualStudio.Code.Engine" Value="${xmlEscape(pkg.engines?.vscode || '^1.85.0')}"/>
      <Property Id="Microsoft.VisualStudio.Code.ExtensionDependencies" Value=""/>
      <Property Id="Microsoft.VisualStudio.Code.ExtensionPack" Value=""/>
      <Property Id="Microsoft.VisualStudio.Code.ExtensionKind" Value="ui,workspace"/>
    </Properties>
  </Metadata>
  <Installation>
    <InstallationTarget Id="Microsoft.VisualStudio.Code"/>
  </Installation>
  <Dependencies/>
  <Assets>
    <Asset Type="Microsoft.VisualStudio.Code.Manifest" Path="extension/package.json" Addressable="true"/>
    <Asset Type="Microsoft.VisualStudio.Services.Content.Details" Path="extension/README.md" Addressable="true"/>
    <Asset Type="Microsoft.VisualStudio.Services.Content.License" Path="extension/LICENSE" Addressable="true"/>
  </Assets>
</PackageManifest>
`;

  fs.writeFileSync(path.join(stage, '[Content_Types].xml'), contentTypes, 'utf8');
  fs.writeFileSync(path.join(stage, 'extension.vsixmanifest'), manifest, 'utf8');

  const vsixName = `PULSARBAR-${pkg.version}-vscode.vsix`;
  const tempVsix = path.join(stage, vsixName);
  execFileSync('zip', ['-q', '-r', '-X', tempVsix, '[Content_Types].xml', 'extension.vsixmanifest', 'extension'], {
    cwd: stage,
  });
  fs.renameSync(tempVsix, path.join(distsDir, vsixName));
  writeChecksums(distsDir);
  console.log('Packaged VS Code extension:', path.join(distsDir, vsixName));
} finally {
  fs.rmSync(stage, { recursive: true, force: true });
}
