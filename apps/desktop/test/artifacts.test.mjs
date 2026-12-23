import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import {execFileSync} from 'node:child_process';
import {checksums, readArtifact} from '../scripts/checksums.mjs';
import {verifiedLoader} from '../scripts/windows-release.mjs';
const out=path.resolve(import.meta.dirname,'../../../dists');
const staging=path.resolve(import.meta.dirname,'../../../dist');
const version=JSON.parse(fs.readFileSync(new URL('../package.json',import.meta.url),'utf8')).version;
function header(file){const fd=fs.openSync(file,'r'),data=Buffer.alloc(4096);fs.readSync(fd,data);fs.closeSync(fd);return data;}
function ar(data){assert.equal(data.subarray(0,8).toString(),'!<arch>\n');let pos=8;const result={};while(pos+60<=data.length){const name=data.subarray(pos,pos+16).toString().trim().replace(/\/$/,'');const size=Number(data.subarray(pos+48,pos+58).toString().trim());assert.ok(Number.isFinite(size)&&size>=0);result[name]=data.subarray(pos+60,pos+60+size);pos+=60+size+(size%2);}return result;}
function tarEntries(data){const result=[];for(let pos=0;pos+512<=data.length;){const h=data.subarray(pos,pos+512);if(!h.some(Boolean))break;const name=h.subarray(0,100).toString().replace(/\0.*$/s,'');const size=parseInt(h.subarray(124,136).toString().replace(/\0/g,'').trim()||'0',8);assert.ok(Number.isFinite(size)&&size>=0);result.push({name,mode:parseInt(h.subarray(100,108).toString().replace(/\0/g,'').trim()||'0',8),data:data.subarray(pos+512,pos+512+size)});pos+=512+Math.ceil(size/512)*512;}return result;}
const windows=path.join(staging,'windows-portable/PULSARBAR.exe');
test('Windows payload is a real x64 PE executable',{skip:!fs.existsSync(windows)},()=>{
 const loader=path.join(staging,'windows-portable/WebView2Loader.dll');
 if(fs.existsSync(loader))verifiedLoader(readArtifact(loader));
 const data=header(windows);assert.equal(data.subarray(0,2).toString(),'MZ');const pe=data.readUInt32LE(0x3c);assert.equal(data.subarray(pe,pe+4).toString(),'PE\0\0');assert.equal(data.readUInt16LE(pe+4),0x8664);
});
const deb=path.join(out,'PULSARBAR-'+version+'-ubuntu-amd64.deb');
test('Ubuntu package contains the Rust executable without Chromium or setuid helpers',{skip:!fs.existsSync(deb)},()=>{
 const members=ar(fs.readFileSync(deb));assert.equal(members['debian-binary'].toString(),'2.0\n');
 const control=tarEntries(zlib.gunzipSync(members['control.tar.gz'])).find(e=>e.name.endsWith('/control'));assert.match(control.data.toString(),/^Package: ai-bar$/m);assert.match(control.data.toString(),/^Architecture: amd64$/m);
 const files=tarEntries(zlib.gunzipSync(members['data.tar.gz']));assert.ok(files.some(e=>e.name.endsWith('/usr/share/applications/ai-bar.desktop')));assert.ok(files.every(e=>!(e.mode&0o6000)));assert.ok(files.every(e=>!/(electron|chrome-sandbox|resources\/app)/i.test(e.name)));assert.match(control.data.toString(),/libwebkit2gtk-4.1-0/);assert.ok(files.every(e=>!e.name.startsWith('/')&&!e.name.split('/').includes('..')));
 const launcher=files.find(e=>e.name.endsWith('/usr/share/applications/ai-bar.desktop'));assert.match(launcher.data.toString(),/^Name=PULSARBAR$/m);
 const svg=files.find(e=>e.name.endsWith('/usr/share/icons/hicolor/scalable/apps/ai-bar.svg'));assert.ok(svg);assert.deepEqual(svg.data,fs.readFileSync(new URL('../app/assets/pulsar-icon.svg',import.meta.url)));
 const elf=files.find(e=>e.name.endsWith('/usr/bin/ai-bar')).data;assert.equal(elf.subarray(0,4).toString('hex'),'7f454c46');assert.equal(elf.readUInt16LE(18),62);
 assert.deepEqual(elf,readArtifact(path.join(out,'ai-bar-linux-x64')));
});
const arch=path.join(out,'PULSARBAR-'+version+'-omarchy-x86_64.pkg.tar.zst');
test('Omarchy package has valid Arch metadata',{skip:!fs.existsSync(arch)},()=>{
 const info=execFileSync('tar',['-xOf',arch,'.PKGINFO'],{encoding:'utf8'});assert.match(info,/^pkgname = ai-bar$/m);assert.match(info,/^arch = x86_64$/m);assert.match(info,/^depend = gtk3$/m);assert.doesNotMatch(info,/example\.invalid/);
});
const sums=path.join(out,'SHA256SUMS');
test('download checksums match the generated artifacts',{skip:!fs.existsSync(sums)},()=>{
 assert.equal(readArtifact(sums).toString('utf8'),checksums(out));
});

const portable=path.join(out,`PULSARBAR-${version}-windows-x64-portable.zip`);
test('portable ZIP matches the staged executable and only includes the pinned DLL when needed',{skip:!fs.existsSync(portable)},()=>{
 const entries=execFileSync('7zz',['l','-ba','-slt',portable],{encoding:'utf8'}).split(/\r?\n/).filter(line=>line.startsWith('Path = ')).map(line=>line.slice(7)).sort();
 const payload=readArtifact(windows);
 const dynamic=payload.includes(Buffer.from('WebView2Loader.dll'));
 assert.deepEqual(entries,dynamic?['PULSARBAR.exe','WebView2Loader.dll']:['PULSARBAR.exe']);
 assert.deepEqual(execFileSync('7zz',['e','-so',portable,'PULSARBAR.exe'],{maxBuffer:32*1024*1024}),payload);
 if(dynamic)verifiedLoader(execFileSync('7zz',['e','-so',portable,'WebView2Loader.dll']));
});

const installer=path.join(out,`PULSARBAR-${version}-windows-x64-setup.exe`);
test('Windows installer includes the x64 app, WebView2 bootstrapper and uninstaller',{skip:!fs.existsSync(installer)},()=>{
 const archive=execFileSync('7zz',['l','-slt',installer],{encoding:'utf8'});
 assert.match(archive,/SubType = NSIS-3 Unicode/);
 for(const name of ['ai-bar-desktop.exe','MicrosoftEdgeWebview2Setup.exe','uninstall.exe'])assert.ok(archive.includes(name),name);
 const payload=execFileSync('7zz',['e','-so',installer,'ai-bar-desktop.exe'],{maxBuffer:32*1024*1024});
 assert.equal(payload.subarray(0,2).toString(),'MZ');
 const pe=payload.readUInt32LE(0x3c);assert.equal(payload.readUInt16LE(pe+4),0x8664);
 assert.ok(payload.includes(Buffer.from('PULSARBAR','utf16le')));
 if(payload.includes(Buffer.from('WebView2Loader.dll')))verifiedLoader(execFileSync('7zz',['e','-so',installer,'WebView2Loader.dll']));
});
