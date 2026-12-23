import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { desktop, outputDirectory, readArtifact, version, writeArtifact, writeChecksums } from './checksums.mjs';
import {execFileSync} from 'node:child_process';
const out = outputDirectory();
const source=process.env.AI_BAR_LINUX_BINARY||path.join(desktop,'src-tauri/target/release/ai-bar-desktop');
if(!fs.existsSync(source))throw Error('Build the Linux Rust executable first, or set AI_BAR_LINUX_BINARY.');
const binary=readArtifact(source);
if(binary.subarray(0,4).toString('hex')!=='7f454c46'||binary.length < 64 || binary[4] !== 2 || binary[5] !== 1 || binary.readUInt16LE(18)!==62)throw Error('Packaging requires a Linux x86_64 ELF executable.');
const work=fs.mkdtempSync(path.join(os.tmpdir(),'ai-bar-tauri-packages-')),data=path.join(work,'data');
try {
 for(const dir of ['usr','usr/bin','usr/share','usr/share/applications','usr/share/icons','usr/share/icons/hicolor','usr/share/icons/hicolor/256x256','usr/share/icons/hicolor/256x256/apps','usr/share/icons/hicolor/scalable','usr/share/icons/hicolor/scalable/apps']){const full=path.join(data,dir);fs.mkdirSync(full,{recursive:true});fs.chmodSync(full,0o755);}
 fs.writeFileSync(path.join(data,'usr/bin/ai-bar'),binary,{mode:0o755});
 fs.chmodSync(path.join(data,'usr/bin/ai-bar'),0o755);
 fs.copyFileSync(path.join(desktop,'app/assets/icon.png'),path.join(data,'usr/share/icons/hicolor/256x256/apps/ai-bar.png'));
 fs.chmodSync(path.join(data,'usr/share/icons/hicolor/256x256/apps/ai-bar.png'),0o644);
 fs.writeFileSync(path.join(data,'usr/share/applications/ai-bar.desktop'),'[Desktop Entry]\nName=PULSARBAR\nComment=AI usage and limits in your system tray\nExec=ai-bar\nIcon=ai-bar\nType=Application\nCategories=Utility;Office;\nTerminal=false\nStartupWMClass=PULSARBAR\n',{mode:0o644});
 fs.chmodSync(path.join(data,'usr/share/applications/ai-bar.desktop'),0o644);
 fs.copyFileSync(path.join(desktop,'app/assets/pulsar-icon.svg'),path.join(data,'usr/share/icons/hicolor/scalable/apps/ai-bar.svg'));
 fs.chmodSync(path.join(data,'usr/share/icons/hicolor/scalable/apps/ai-bar.svg'),0o644);
 const size=binary.length+fs.statSync(path.join(desktop,'app/assets/pulsar-icon.svg')).size+fs.statSync(path.join(desktop,'app/assets/icon.png')).size;
 const control=path.join(work,'control');fs.mkdirSync(control,{mode:0o755});fs.chmodSync(control,0o755);
 fs.writeFileSync(path.join(control,'control'),`Package: ai-bar\nVersion: ${version}\nArchitecture: amd64\nMaintainer: PULSARBAR Contributors\nInstalled-Size: ${Math.ceil(size/1024)}\nSection: utils\nPriority: optional\nDepends: libc6 (>= 2.36), libwebkit2gtk-4.1-0, libgtk-3-0 | libgtk-3-0t64, libayatana-appindicator3-1, libsecret-1-0\nDescription: AI usage and remaining limits in the system tray\n Rust and Tauri dashboard for Claude, Codex, Antigravity and AMP Code.\n`,{mode:0o644});
 fs.chmodSync(path.join(control,'control'),0o644);
 // Both GNU tar (Linux) and bsdtar (macOS) can produce root-owned archives without AppleDouble files.
 const tarOwner=process.platform==='darwin'?['--uid','0','--gid','0','--uname','root','--gname','root']:['--owner=0','--group=0'];
 const tarEnv={...process.env,COPYFILE_DISABLE:'1'};
 const tar=(dir,file,gzip=true,entries=['.'])=>execFileSync('tar',['--format=ustar',...tarOwner,gzip?'-czf':'-cf',file,'-C',dir,...entries],{env:tarEnv});
 const controlTar=path.join(work,'control.tar.gz'),dataTar=path.join(work,'data.tar.gz');tar(control,controlTar);tar(data,dataTar);
 function arEntry(name,buffer){const header=(name+'/').padEnd(16)+String(Math.floor(Date.now()/1000)).padEnd(12)+'0'.padEnd(6)+'0'.padEnd(6)+'100644'.padEnd(8)+String(buffer.length).padEnd(10)+'\x60\n';return Buffer.concat([Buffer.from(header),buffer,...(buffer.length%2?[Buffer.from('\n')]:[])]);}
 fs.writeFileSync(path.join(work,`PULSARBAR-${version}-ubuntu-amd64.deb`),Buffer.concat([Buffer.from('!<arch>\n'),arEntry('debian-binary',Buffer.from('2.0\n')),arEntry('control.tar.gz',fs.readFileSync(controlTar)),arEntry('data.tar.gz',fs.readFileSync(dataTar))]));
 fs.writeFileSync(path.join(data,'.PKGINFO'),`pkgname = ai-bar\npkgbase = ai-bar\npkgver = ${version}-1\npkgdesc = AI usage and remaining limits in the system tray\nbuilddate = ${Math.floor(Date.now()/1000)}\npackager = PULSARBAR Contributors\nsize = ${size}\narch = x86_64\nlicense = MIT\n`+['glibc','webkit2gtk-4.1','gtk3','libayatana-appindicator'].map(x=>'depend = '+x+'\n').join('')+'optdepend = gnome-keyring: credential storage for additional AMP accounts\n');
 const archive=path.join(work,'omarchy.tar');tar(data,archive,false,['.PKGINFO','usr']);
 execFileSync('zstd',['-q','-T0','-f',archive,'-o',path.join(work,`PULSARBAR-${version}-omarchy-x86_64.pkg.tar.zst`)]);
 for (const name of [`PULSARBAR-${version}-ubuntu-amd64.deb`, `PULSARBAR-${version}-omarchy-x86_64.pkg.tar.zst`]) {
   writeArtifact(path.join(out, name), readArtifact(path.join(work, name)));
 }
 writeArtifact(path.join(out, 'ai-bar-linux-x64'), binary, 0o755);
 writeChecksums(out);
 console.log('Built Ubuntu and Omarchy packages in '+out);
} finally {fs.rmSync(work,{recursive:true,force:true});}
