export const providers = [
  {id:'claude', name:'Claude', color:'#D97757', icon:'claude-icon.ico', url:'https://claude.ai/settings/usage'},
  {id:'codex', name:'ChatGPT / Codex', color:'#10A37F', icon:'codex-icon.png', url:'https://chatgpt.com/codex/settings/usage'},
  {id:'gemini', name:'Gemini / Antigravity', color:'#4F8EF7', icon:'gemini-icon.png', url:'https://antigravity.google/'},
  {id:'amp', name:'AMP Code', color:'#A78BFA', icon:'amp-icon.png', url:'https://ampcode.com/settings'},
  {id:'grok', name:'Grok', color:'#77869E', icon:'grok-icon.svg', url:'https://grok.com/dashboard/usage'}
];
export function validPercent(value) {
  if (typeof value !== 'number' || !Number.isFinite(value) || value < 0 || value > 100) throw Error('Provider returned an invalid percentage.');
  return value;
}
export function planFromLabels(labels=[]) {
  for (const label of labels) {
    const match=label.trim().match(/^[^·\n]+[·\n]\s*(Free|Pro|Ultra|Max(?:\s*\((?:5|20)[x×]\))?|Team|Enterprise)\s*$/i);
    if(match&&!/upgrade|switch|try|choose|compare|explore|learn|buy|subscribe/i.test(label.slice(0,label.lastIndexOf(match[1])))) return match[1];
  }
  return null;
}
function isoFromEpochSeconds(seconds) {
  if (typeof seconds !== 'number' || !Number.isFinite(seconds)) return null;
  const date = new Date(seconds * 1000);
  return Number.isFinite(date.getTime()) ? date.toISOString() : null;
}
export function decodeCodex(data, now=Date.now()) {
  const buckets=Object.keys(data.rateLimitsByLimitId||{}).length ? data.rateLimitsByLimitId : data.rateLimits ? {[data.rateLimits.limitId||'codex']:data.rateLimits} : {};
  const windows=[];
  for(const [id,bucket] of Object.entries(buckets).sort(([a],[b])=>a==='codex'?-1:b==='codex'?1:a.localeCompare(b))) {
    for(const key of ['primary','secondary']) {
      const w=bucket[key]; if(!w) continue;
      const mins=w.windowDurationMins;
      const period=mins===10080?'Weekly':mins===300?'5-hour session':mins>0?mins%1440===0?(mins/1440)+'-day limit':mins%60===0?(mins/60)+'-hour limit':mins+'-minute limit':'Current limit';
      windows.push({id:id+'.'+key, title:(id==='codex'?'Codex':bucket.limitName||id)+' · '+period, used:validPercent(w.usedPercent), resetsAt:isoFromEpochSeconds(w.resetsAt), windowMs:mins>0?mins*60000:null});
    }
  }
  if(!windows.length) throw Error('No subscription limits returned. Connect Codex using your ChatGPT account.');
  const bucket=buckets.codex||data.rateLimits||Object.values(buckets)[0];
  const resetData=data.rateLimitResetCredits;
  const resets=(resetData?.credits||[]).filter(r=>r.status==='available'&&(!r.expiresAt||(typeof r.expiresAt==='number'&&Number.isFinite(r.expiresAt)&&r.expiresAt*1000>now))).map((r,i)=>({id:r.id||String(i),title:r.title||'Full reset',expiresAt:isoFromEpochSeconds(r.expiresAt)}));
  const rawBalance=bucket.credits?.balance;
  const numericBalance=rawBalance!=null?Number(rawBalance):NaN;
  const balanceText=bucket.credits?.unlimited?'Unlimited':rawBalance!=null?(Number.isFinite(numericBalance)?numericBalance.toLocaleString('en-US',{maximumFractionDigits:8}):String(rawBalance))+' remaining':'Not reported';
  return {plan:bucket.planType||null, windows, resets, resetCount:Number.isInteger(resetData?.availableCount)?resetData.availableCount:null, credits:[{id:'codex',title:'Codex usage credits',value:balanceText}], fetchedAt:new Date(now).toISOString()};
}
export function decodeGemini(value, now=Date.now()) {
  if(value.status!=='SUCCESS'||value.command?.name!=='usage') throw Error('Sign in to Antigravity CLI (agy) first.');
  const windows=[];
  for(const group of value.command.data?.groups||[]) for(const bucket of group.buckets||[]) {
    if(bucket.remaining_fraction==null) continue;
    if(typeof bucket.remaining_fraction!=='number') throw Error('Invalid Antigravity quota.');
    const used=validPercent((1-bucket.remaining_fraction)*100);
    const family=/gemini/i.test(group.name)?'Gemini':'Claude / GPT';
    const reset=Date.parse(bucket.reset_time);
    windows.push({id:group.name+'.'+bucket.id,title:family+' · '+(bucket.window==='weekly'?'Weekly':bucket.window==='5h'?'5-hour session':bucket.name), group:family,used,resetsAt:reset>86400000?new Date(reset).toISOString():null,windowMs:bucket.window==='weekly'?604800000:bucket.window==='5h'?18000000:null});
  }
  if(!windows.length) throw Error('No Antigravity allowances reported.');
  return {plan:value.command.data.plan||value.command.data.tier||null,windows,credits:[],resets:[],resetCount:null,fetchedAt:new Date(now).toISOString()};
}
export function parseAmp(text, now=Date.now()) {
  text=text.replace(/\x1b\[[0-9;]*[A-Za-z]/g,'').replaceAll('**','');
  const credits=[]; const windows=[];
  for(const line of text.split('\n')) {
    let m=line.match(/^Individual credits:\s*\$(\d[\d,]*(?:\.\d+)?) remaining/i);
    if(m){const amount=Number(m[1].replaceAll(',',''));if(Number.isFinite(amount))credits.push({id:'personal',title:'Personal credits',value:'$'+amount.toFixed(2)});}
    m=line.match(/^Workspace (.+?):\s*\$(\d[\d,]*(?:\.\d+)?) remaining/i);
    if(m){const amount=Number(m[2].replaceAll(',',''));if(Number.isFinite(amount))credits.push({id:'workspace-'+m[1],title:'Workspace · '+m[1],value:'$'+amount.toFixed(2)});}
  }
  for(const [id,regex] of [['Agent usage',/agent usage \$(\d[\d,]*(?:\.\d+)?) of \$(\d[\d,]*(?:\.\d+)?) remaining/i],['Orb hours',/orb usage (\d[\d,]*(?:\.\d+)?)h of (\d[\d,]*(?:\.\d+)?)h/i],['Free allowance',/^(?:Amp )?Free:\s*\$(\d[\d,]*(?:\.\d+)?)(?:\s*\/\s*\$|\s+of\s+\$)(\d[\d,]*(?:\.\d+)?) remaining/im]]) {
    const m=text.match(regex); if(m) { const remaining=Number(m[1].replaceAll(',','')),total=Number(m[2].replaceAll(',','')); if(!(total>0)||!Number.isFinite(remaining)||!Number.isFinite(total)) throw Error('Invalid AMP allowance.'); windows.push({id,title:id,used:validPercent((1-remaining/total)*100),resetsAt:null,windowMs:null}); credits.push({id:id+'-balance',title:id,value:m[1]+' of '+m[2]+(id==='Orb hours'?'h':' USD')}); }
  }
  if(!credits.length&&!windows.length) throw Error('AMP usage unavailable. Run amp login first.');
  return {email:text.match(/^Signed in as ([^\s]+@[^\s]+)/m)?.[1]||null,plan:text.match(/^Amp (.+?) Tier:/mi)?.[1]||null,windows,credits,resets:[],resetCount:null,fetchedAt:new Date(now).toISOString()};
}
function resetDate(label, now) {
  if(!label) return null;
  let m=label.match(/in\s+(?:(\d+)d\s*)?(?:(\d+)h\s*)?(?:(\d+)m(?:in)?)?/i);
  if(m&&m.slice(1).some(Boolean)) return new Date(now+(Number(m[1]||0)*86400+Number(m[2]||0)*3600+Number(m[3]||0)*60)*1000).toISOString();
  const explicit=Date.parse(label.replace(/^resets?\s+/i,''));
  if(Number.isFinite(explicit)&&explicit>now) return new Date(explicit).toISOString();
  const days=['sunday','monday','tuesday','wednesday','thursday','friday','saturday'];
  m=label.match(/(sunday|monday|tuesday|wednesday|thursday|friday|saturday)\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(AM|PM)/i);
  if(m) {const d=new Date(now);let h=Number(m[2])%12+(m[4].toUpperCase()==='PM'?12:0); d.setDate(d.getDate()+(days.indexOf(m[1].toLowerCase())-d.getDay()+7)%7);d.setHours(h,Number(m[3]||0),0,0);if(d.getTime()<=now)d.setDate(d.getDate()+7);return d.toISOString();}
  return null;
}
export function parseClaude(page, now=Date.now()) {
  const lines=page.text.replaceAll('\u00a0',' ').split('\n').map(s=>s.trim()).filter(Boolean);
  const labels=new Map([['current session','Current session'],['this week','All models · Weekly'],['all models','All models · Weekly'],['fable this week','Fable · Weekly'],['fable only','Fable · Weekly'],['fable','Fable · Weekly'],['sonnet only','Sonnet · Weekly'],['opus only','Opus · Weekly']]);
  const windows=[];
  for(let i=0;i<lines.length;i++) if(labels.has(lines[i].toLowerCase())) {
    const title=labels.get(lines[i].toLowerCase()); let used=null,reset=null;
    for(let j=i+1;j<Math.min(i+7,lines.length);j++) {
      if(labels.has(lines[j].toLowerCase())) break;
      const m=lines[j].match(/(\d+(?:\.\d+)?)%\s*(used|left|remaining)/i);
      if(m) used=validPercent(/used/i.test(m[2])?Number(m[1]):100-Number(m[1]));
      if(/^resets?\b/i.test(lines[j])) reset=lines[j];
    }
    if(used!==null&&!windows.some(w=>w.title===title)) windows.push({id:title,title,used,resetsAt:resetDate(reset,now),resetDescription:reset,windowMs:/Weekly/.test(title)?604800000:/session/.test(title)?18000000:null});
  }
  if(!windows.length) throw Error('Open the English Claude Usage page, then refresh.');
  const credits=[];
  for(const [label,id] of [['Cloud session credits','cloud'],['Usage credits','usage']]) {
    const index=lines.findIndex(s=>s.toLowerCase()===label.toLowerCase()); if(index<0) continue;
    const section=lines.slice(index+1,index+7);
    const value=section.find(s=>/(?:CA\$|US\$|\$)\s*[\d,.]+/.test(s));
    if(value) credits.push({id,title:label,value,detail:section.find(s=>/^expires?/i.test(s))||null,enabled:id==='usage'?page.usageCreditsEnabled:null});
  }
  let resetCount=null;
  if(lines.some(s=>/no (?:manual |limit )?resets? available/i.test(s))) resetCount=0;
  const count=lines.join('\n').match(/(\d+)\s+(?:manual |limit )?resets? available/i); if(count) resetCount=Number(count[1]);
  return {email:page.email||null,plan:planFromLabels(page.accountLabels)||page.plan||null,windows,credits,resetCount,resets:[],fetchedAt:new Date(now).toISOString()};
}
export function pace(window, now=Date.now()) {
  const end=Date.parse(window.resetsAt), duration=window.windowMs;
  if(!duration||!Number.isFinite(end)||end<=now) return null;
  const elapsed=now-(end-duration);
  if(elapsed<0||elapsed>=duration) return null;
  const expected=elapsed/duration*100, delta=Math.round(window.used-expected);
  const runout=window.used>0&&elapsed>0?now+((100-window.used)/window.used)*elapsed:null;
  return {expected,delta,runout:runout<end?runout:null,elapsedPercent:expected};
}
export function insights(readings, settings={}, now=Date.now()) {
  const result=[];const ahead=Number(settings.ahead||10),behind=Number(settings.behind||15),minimum=Number(settings.minimumElapsed||20);
  for(const r of readings) {
    const fetched=Date.parse(r.fetchedAt);
    if(r.error||!Number.isFinite(fetched)||now-fetched>3600000)continue;
    for(const w of r.windows||[]) {
      const p=pace(w,now);if(!p)continue;
      if(w.used>=100)result.push({provider:r.provider,account:r.id,window:w.id,kind:'fast',title:r.name+' · '+w.title+' limit reached',detail:(r.email||'Account email unavailable')+' · 100% used',urgency:now,delta:p.delta});
      else if(p.delta>=ahead&&p.runout)result.push({provider:r.provider,account:r.id,window:w.id,kind:'fast',title:r.name+' · '+w.title+' is '+p.delta+' pts ahead of pace',detail:(r.email||'Account email unavailable')+' · runs out '+new Date(p.runout).toLocaleString([], {weekday:'short',hour:'numeric',minute:'2-digit',hour12:true}),urgency:p.runout,delta:p.delta});
      else if(p.delta<=-behind&&p.expected>=minimum)result.push({provider:r.provider,account:r.id,window:w.id,kind:'unused',title:r.name+' · '+w.title+' is '+(-p.delta)+' pts behind pace',detail:(r.email||'Account email unavailable')+' · '+Math.round(w.used)+'% used',urgency:Date.parse(w.resetsAt),delta:p.delta});
    }
    for(const reset of r.resets||[]) { const expiry=Date.parse(reset.expiresAt); if(expiry>now&&expiry-now<=604800000)result.push({provider:r.provider,account:r.id,kind:'unused',title:r.name+' · '+reset.title+' expires soon',detail:(r.email||'Account email unavailable')+' · '+new Date(expiry).toLocaleDateString(),urgency:expiry}); }
  }
  return result.sort((a,b)=>a.urgency-b.urgency);
}
export function normalizeOrder(order=[]) { return [...new Set([...order,...providers.map(p=>p.id)])].filter(id=>providers.some(p=>p.id===id)); }
export function observedWeeks(samples, accountId, windowId, now=Date.now(), count=8) {
  const weeks=[];
  const total=Math.max(1,Math.min(26,Math.round(Number(count)||8)));
  const monday=new Date(now); monday.setHours(0,0,0,0);monday.setDate(monday.getDate()-(monday.getDay()+6)%7);
  const ranges=[];
  for(let i=0;i<total;i++) {const start=new Date(monday);start.setDate(start.getDate()-i*7);const end=new Date(start);end.setDate(end.getDate()+7);ranges.push({start,end,startMs:start.getTime(),endMs:end.getTime()});}
  const earliestMs=ranges[ranges.length-1].startMs,latestMs=ranges[0].endMs;
  const accountSamples=[];
  for(const s of samples||[]){
    if(s.id!==accountId)continue;
    const ts=Date.parse(s.fetchedAt);
    if(Number.isFinite(ts)&&ts>=earliestMs&&ts<latestMs)accountSamples.push({ts,fetchedAt:s.fetchedAt,windows:s.windows||[],credits:s.credits||[]});
  }
  accountSamples.sort((a,b)=>a.ts-b.ts);
  for(const {start,end,startMs,endMs} of ranges) {
    let peak=-Infinity,count=0,resetDrops=0,firstReading=null,lastReading=null,latestCredits=[];
    let prevUsed=null,prevReset=null;
    for(const s of accountSamples){
      if(s.ts<startMs||s.ts>=endMs)continue;
      const w=s.windows.find(x=>x.id===windowId);
      if(!w)continue;
      count++;
      if(!firstReading)firstReading=s.fetchedAt;
      lastReading=s.fetchedAt;
      latestCredits=s.credits;
      if(typeof w.used==='number'&&Number.isFinite(w.used)){
        if(w.used>peak)peak=w.used;
        const resetMs=Date.parse(w.resetsAt);
        if(prevUsed!=null){
          const dropped=w.used<prevUsed-0.5;
          const shifted=Number.isFinite(prevReset)&&Number.isFinite(resetMs)&&resetMs-prevReset>300000;
          if(dropped||shifted)resetDrops++;
        }
        prevUsed=w.used;
        prevReset=resetMs;
      }
    }
    weeks.push({start:start.toISOString(),end:end.toISOString(),peak:Number.isFinite(peak)?peak:null,count,resetDrops,firstReading,lastReading,latestCredits});
  }
  return weeks;
}
export function recordSample(samples, reading) {
  const ts=Date.parse(reading?.fetchedAt);
  if(!Number.isFinite(ts)||reading.error) return samples;
  const last=samples.findLast(s=>s.id===reading.id);if(last?.fetchedAt===reading.fetchedAt)return samples;
  let next=samples;
  const lastTs=last?Date.parse(last.fetchedAt):NaN;
  const resetsChanged=(a,b)=>{const am=Date.parse(a),bm=Date.parse(b);if(Number.isFinite(am)&&Number.isFinite(bm))return Math.abs(am-bm)>300000;return a!==b;};
  const droppedOrAdded=last&&((reading.windows||[]).some(w=>{const old=last.windows?.find(x=>x.id===w.id);return !old||w.used<old.used||resetsChanged(old.resetsAt,w.resetsAt);})||(last.windows||[]).some(old=>!(reading.windows||[]).some(w=>w.id===old.id)));
  if(last&&Number.isFinite(lastTs)&&Math.floor(lastTs/900000)===Math.floor(ts/900000)&&!droppedOrAdded) next=samples.filter(s=>s!==last);
  const cutoff=ts-26*604800000;
  return [...next,{id:reading.id,provider:reading.provider,fetchedAt:reading.fetchedAt,windows:reading.windows,credits:reading.credits}].filter(s=>{const t=Date.parse(s.fetchedAt);return Number.isFinite(t)&&t>=cutoff;});
}

export function renewalDateForAccount(settings,id,now=new Date()) {
  const parse=value=>{if(!/^\d{4}-\d{2}-\d{2}$/.test(value||''))return null;const [y,m,d]=value.split('-').map(Number),date=new Date(y,m-1,d);return date.getFullYear()===y&&date.getMonth()===m-1&&date.getDate()===d?date:null;};
  const today=new Date(now.getFullYear(),now.getMonth(),now.getDate());
  const reported=parse(settings.reportedRenewalDates?.[id]);
  if(reported&&reported>=today)return {date:reported,source:'service'};
  const anchor=parse(settings.renewalDates?.[id]);if(!anchor)return null;
  for(let offset=0;offset<2;offset++){
    const start=new Date(now.getFullYear(),now.getMonth()+offset,1),days=new Date(start.getFullYear(),start.getMonth()+1,0).getDate();
    const date=new Date(start.getFullYear(),start.getMonth(),Math.min(anchor.getDate(),days));
    if(date>=today)return {date,source:'manual'};
  }
  return null;
}
