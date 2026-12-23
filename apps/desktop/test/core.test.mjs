import test from 'node:test';
import assert from 'node:assert/strict';
import {decodeCodex,decodeGemini,parseAmp,parseClaude,planFromLabels,insights,recordSample,observedWeeks,normalizeOrder} from '../app/core.mjs';
const now=Date.now(),week=604800000;
test('Claude plan comes from the account label, not an upsell',()=>{
 assert.equal(planFromLabels(['Upgrade to Pro','Taylor · Ultra']),'Ultra');
 assert.equal(planFromLabels(['Max (20x)'] ),null);
 assert.equal(planFromLabels(['Taylor\nMax (20×)']),'Max (20×)');
});
test('Claude separates Fable, credits, unknown resets and usage',()=>{
 const result=parseClaude({text:'Usage limits\nCurrent session\n12% used\nResets in 2h 0m\nWeekly limits\nAll models\n29% used\nResets Saturday 3:00 AM\nFable\n52% used\nResets Saturday 3:00 AM\nUsage credits\nCA$0\nNo manual resets available',accountLabels:['Taylor · Ultra'],usageCreditsEnabled:false},now);
 assert.equal(result.plan,'Ultra');assert.deepEqual(result.windows.map(w=>w.used),[12,29,52]);assert.equal(result.credits[0].value,'CA$0');assert.equal(result.credits[0].enabled,false);assert.equal(result.resetCount,0);
 assert.throws(()=>parseClaude({text:'Please sign in'}));
});
test('Codex actual durations, reset status and near-zero credit balance',()=>{
 const result=decodeCodex({rateLimits:{planType:'prolite',primary:{usedPercent:20,windowDurationMins:10080,resetsAt:(now+week*.8)/1000},credits:{balance:'0E-10'}},rateLimitResetCredits:{availableCount:2,credits:[{id:'a',status:'available',expiresAt:(now+86400000)/1000},{id:'b',status:'used',expiresAt:(now+week)/1000}]}},now);
 assert.equal(result.plan,'prolite');assert.equal(result.windows[0].windowMs,week);assert.equal(result.resetCount,2);assert.equal(result.resets.length,1);assert.equal(result.credits[0].value,'0 remaining');
 assert.throws(()=>decodeCodex({}));assert.throws(()=>decodeCodex({rateLimits:{primary:{usedPercent:101}}}));
});
test('Antigravity Gemini and partner pools are never merged',()=>{
 const data={status:'SUCCESS',command:{name:'usage',data:{groups:[{name:'Gemini models',buckets:[{id:'weekly',window:'weekly',remaining_fraction:.94,reset_time:new Date(now+week*.74).toISOString()}]},{name:'Claude and GPT models',buckets:[{id:'weekly',window:'weekly',remaining_fraction:1,reset_time:'1970-01-01T00:00:00Z'}]}]}}};
 const result=decodeGemini(data,now);assert.equal(result.windows.length,2);assert.equal(result.windows[0].group,'Gemini');assert.equal(result.windows[1].group,'Claude / GPT');assert.equal(result.windows[1].resetsAt,null);assert.equal(result.plan,null);
 data.command.data.groups[0].buckets[0].remaining_fraction=2;assert.throws(()=>decodeGemini(data));
});
test('AMP personal and workspace credit balances stay distinct',()=>{
 const result=parseAmp('Signed in as personal@example.invalid\n**Individual credits:** $0.17 remaining\n**Workspace company:** $0.00 remaining');
 assert.equal(result.email,'personal@example.invalid');assert.deepEqual(result.credits.map(c=>c.title),['Personal credits','Workspace · company']);assert.equal(result.plan,null);assert.throws(()=>parseAmp('Sign in first'));
 assert.equal(parseAmp('Amp Megawatt Tier: agent usage $10 of $20 remaining').plan,'Megawatt');
});
test('insights use the confirmed thresholds and avoid fresh/unknown windows',()=>{
 const readings=[{id:'work',provider:'claude',name:'Claude',email:'work@example.invalid',fetchedAt:new Date(now).toISOString(),windows:[{id:'fable',title:'Fable',used:52,resetsAt:new Date(now+week*.67).toISOString(),windowMs:week},{id:'all',title:'All models',used:29,resetsAt:new Date(now+week*.67).toISOString(),windowMs:week},{id:'unknown',title:'Weekly',used:99,windowMs:week}],resets:[]},{id:'google',provider:'gemini',name:'Gemini',fetchedAt:new Date(now).toISOString(),windows:[{id:'g',title:'Weekly',used:6,resetsAt:new Date(now+week*.74).toISOString(),windowMs:week},{id:'fresh',title:'Weekly',used:0,resetsAt:new Date(now+week*.99).toISOString(),windowMs:week}]}];
 const result=insights(readings,{},now);assert.equal(result.length,2);assert.equal(result.find(i=>i.kind==='fast').delta,19);assert.equal(result.find(i=>i.kind==='unused').delta,-20);assert.equal(insights(readings,{ahead:20},now).length,1);
 assert.equal(insights(readings,{},now+3600001).length,0);
});
test('account history retains observed resets and never mixes accounts',()=>{
 const r={id:'a',provider:'claude',fetchedAt:new Date(now).toISOString(),windows:[{id:'weekly',used:80,resetsAt:null}],credits:[]};
 let history=recordSample([],r);history=recordSample(history,r);assert.equal(history.length,1);
 history=recordSample(history,{...r,id:'b',windows:[{id:'weekly',used:10}]});
 history=recordSample(history,{...r,fetchedAt:new Date(now+1000).toISOString(),windows:[{id:'weekly',used:0,resetsAt:null}]});
 assert.equal(history.length,3);assert.equal(observedWeeks(history,'a','weekly',now+1000)[0].peak,80);assert.equal(observedWeeks(history,'a','weekly',now+1000,12).length,12);assert.equal(observedWeeks(history,'a','weekly',now+1000,12)[0].resetDrops,1);assert.equal(observedWeeks(history,'b','weekly',now+1000)[0].peak,10);assert.equal(observedWeeks(history,'missing','weekly')[0].peak,null);
});
test('provider ordering normalizes missing and duplicate names',()=>assert.deepEqual(normalizeOrder(['amp','unknown','amp']),['amp','claude','codex','gemini','grok']));
test('malformed timestamps never wipe history or bypass staleness checks',()=>{
 const r={id:'a',provider:'claude',fetchedAt:new Date(now).toISOString(),windows:[{id:'weekly',used:50,resetsAt:new Date(now+week*.6).toISOString(),windowMs:week}],credits:[]};
 const history=recordSample([],r);
 assert.equal(recordSample(history,{...r,fetchedAt:'not-a-date'}).length,1);
 assert.equal(insights([{...r,name:'Claude',fetchedAt:'not-a-date'}],{},now).length,0);
 assert.throws(()=>decodeGemini({status:'SUCCESS',command:{name:'usage',data:{groups:[{name:'Gemini',buckets:[{id:'w',window:'weekly',remaining_fraction:''}]}]}}}));
});
