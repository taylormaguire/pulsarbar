import fs from 'node:fs';
const colors=['#F4F6FA','#C7DCFF','#E4D8FF','#FFD9C7','#B9F4E4'];
const stars=Array.from({length:165},(_,i)=>{
 const x=((i*137+31)%997)/997*760,y=((i*211+67)%991)/991*1040,bright=i%9===0,r=bright?1.1:.4+i%4*.1,color=colors[i%colors.length];
 return (bright?`<circle cx="${x}" cy="${y}" r="4" fill="${color}" opacity=".08"/>`:'')+`<circle cx="${x}" cy="${y}" r="${r}" fill="${color}" opacity="${bright?.7:.18+i%5*.07}"/>`;
}).join('');
const rings=[.42,.68,.96,1.28].map((m,i)=>`<circle cx="410" cy="350" r="${365*m}" fill="none" stroke="white" stroke-opacity="${.065-i*.009}" stroke-width=".65" ${i%2?'stroke-dasharray="3 8"':''}/>`).join('');
const svg=`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 760 1040"><defs><radialGradient id="blue"><stop stop-color="#4F8EF7" stop-opacity=".2"/><stop offset="1" stop-color="#4F8EF7" stop-opacity="0"/></radialGradient><radialGradient id="violet"><stop stop-color="#A78BFA" stop-opacity=".13"/><stop offset="1" stop-color="#A78BFA" stop-opacity="0"/></radialGradient><radialGradient id="amber"><stop stop-color="#D97757" stop-opacity=".09"/><stop offset="1" stop-color="#D97757" stop-opacity="0"/></radialGradient></defs><rect width="760" height="1040" fill="#05060A"/><ellipse cx="418" cy="20" rx="646" ry="646" fill="url(#blue)"/><ellipse cx="722" cy="570" rx="532" ry="532" fill="url(#violet)"/><ellipse cx="23" cy="364" rx="418" ry="418" fill="url(#amber)"/>${rings}${stars}</svg>`;
fs.writeFileSync(new URL('../app/assets/pulsar-space.svg',import.meta.url),svg);
