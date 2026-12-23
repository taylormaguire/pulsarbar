import fs from 'node:fs';
import path from 'node:path';
const root=path.resolve(import.meta.dirname,'../app/assets');
// icon.png is rendered from the shared Pulsar SVG by apps/macos/Scripts/generate-icons.swift.
const image=fs.readFileSync(path.join(root,'icon.png'));
const ico=Buffer.alloc(22);ico.writeUInt16LE(1,2);ico.writeUInt16LE(1,4);ico.writeUInt16LE(1,10);ico.writeUInt16LE(32,12);ico.writeUInt32LE(image.length,14);ico.writeUInt32LE(22,18);
fs.writeFileSync(path.join(root,'icon.ico'),Buffer.concat([ico,image]));
