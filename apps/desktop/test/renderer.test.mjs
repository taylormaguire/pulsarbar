import test from 'node:test';
import assert from 'node:assert/strict';

test('dashboard controls persist insight placement, hide unconnected providers, and select visual themes',async()=>{
 const stored={settings:{theme:'flat',layout:'onePage',showUsed:true,showInsights:true,insightsPlacement:'top',activeProviders:[],badge:true,interval:5,plans:{},commands:{},order:['claude','codex']},accounts:[{id:'claude',provider:'claude',primary:true},{id:'codex',provider:'codex',primary:true}],readings:[{id:'codex',provider:'codex',fetchedAt:new Date().toISOString(),windows:[{id:'weekly',title:'Codex · Weekly',used:10,resetsAt:new Date(Date.now()+3*86400000).toISOString()}],credits:[]}],history:[],ampReports:[]};
 const menu={offsetWidth:244,offsetHeight:42,style:{}};
 const formFields={'.context-menu':menu};
 const listeners={},app={innerHTML:''},error={hidden:true,append(){},setAttribute(){}};
 let submitted;
 const originalInterval=globalThis.setInterval;
 globalThis.setInterval=()=>0;
 globalThis.document={activeElement:null,body:{className:''},querySelector:selector=>selector==='#app'?app:Object.hasOwn(formFields,selector)?formFields[selector]:error,addEventListener:(name,callback)=>{listeners[name]=callback;}};
 globalThis.window={innerWidth:760,innerHeight:820,__TAURI__:{core:{invoke:async(command,args)=>{if(command==='settings')Object.assign(stored.settings,args.value);if(command==='add_account'){submitted=args.value;assert.equal(formFields['#new-token'].value,'');}return structuredClone(stored);}},event:{listen:async()=>()=>{}}}};
 try {
  await import('../app/renderer.mjs');await new Promise(resolve=>setImmediate(resolve));
  const change=async(id,value)=>listeners.change({target:{id,value,checked:value,dataset:{}}});
  const click=async(action,value,id)=>listeners.click({target:{closest:()=>({dataset:{action,value,id}})}});
  assert.ok(app.innerHTML.includes('<h1 aria-label="PULSARBAR">'));assert.ok(app.innerHTML.includes('assets/pulsarbar-logo.svg'));assert.ok(app.innerHTML.includes('assets/pulsarbar-logo-light.svg'));
  assert.ok(!app.innerHTML.slice(0,app.innerHTML.indexOf('</header>')).includes('Updated '));assert.ok(app.innerHTML.slice(app.innerHTML.indexOf('<footer>')).includes('Updated '));
  assert.ok(app.innerHTML.indexOf('class="insights surface"')<app.innerHTML.indexOf('<main'));
  await change('insightsPlacement','bottom');
  assert.ok(app.innerHTML.indexOf('class="insights surface"')>app.innerHTML.indexOf('</main>'));
  assert.ok(app.innerHTML.indexOf('class="insights surface"')<app.innerHTML.indexOf('<footer>'));
  await change('showInsights',false);assert.ok(!app.innerHTML.includes('class="insights surface"'));assert.equal(stored.settings.badge,true);assert.equal(stored.settings.insightsPlacement,'bottom');
  assert.ok(!app.innerHTML.includes('data-provider="claude"'));assert.ok(app.innerHTML.includes('data-provider="codex"'));assert.ok(!app.innerHTML.includes('Hide all unconnected providers'));
  await click('layout','tabs');assert.ok(!app.innerHTML.includes('data-provider="claude"'));assert.ok(app.innerHTML.includes('Codex · Weekly'));
  // A refresh failure must preserve a provider with an earlier successful reading.
  stored.readings[0].error='Offline';await change('showInsights',true);assert.ok(app.innerHTML.includes('data-provider="codex"'));assert.ok(!app.innerHTML.includes('Hide all unconnected providers'));
  await click('page','settings');await click('settings-tab','accounts');assert.ok(app.innerHTML.includes('data-id="claude"'));
  await click('settings-tab','appearance');assert.ok(app.innerHTML.includes('class="theme-options"'));assert.ok(app.innerHTML.includes('data-theme="pulsarProviderColors"'));
  await click('theme','omarchyProviderColors');assert.equal(stored.settings.theme,'omarchyProviderColors');assert.ok(app.innerHTML.includes('Omarchy + Spectrum'));
  await click('theme','pulsarProviderColors');assert.equal(stored.settings.theme,'pulsarProviderColors');assert.equal(document.body.className,'pulsarProviderColors');
  await click('page','usage');await change('showInsights',true);
  const rightClick=(kind,id)=>{
   let handled=false;
   listeners.contextmenu({clientX:740,clientY:800,preventDefault(){handled=true;},target:{isContentEditable:kind==='editable',closest:selector=>selector==='.insights'?(kind==='insights'?{}:null):selector==='.account-row'&&kind==='provider'?{dataset:{account:id}}:null}});
   return handled;
  };
  rightClick('insights');assert.ok(app.innerHTML.includes('aria-label="Insights options"'));assert.ok(!app.innerHTML.includes('NaNpx'));
  await click('ctx-insights-position','bottom');assert.equal(stored.settings.insightsPlacement,'bottom');
  rightClick('insights');await click('ctx-insights-show');assert.equal(stored.settings.showInsights,false);assert.ok(!app.innerHTML.includes('class="insights surface"'));
  assert.equal(rightClick('editable'),false);
  assert.equal(rightClick('blank'),true);
  assert.ok(app.innerHTML.includes('aria-label="Dashboard options"'));
  assert.ok(app.innerHTML.includes('aria-checked="false" data-action="ctx-insights-show"'));
  assert.equal(menu.style.left,'508px');assert.equal(menu.style.top,'770px');
  await click('ctx-insights-show');
  assert.equal(stored.settings.showInsights,true);assert.equal(stored.settings.badge,true);
  assert.ok(app.innerHTML.indexOf('class="insights surface"')>app.innerHTML.indexOf('</main>'));
  rightClick('provider','codex');assert.ok(!app.innerHTML.includes('Hide when unconnected'));
  assert.ok(app.innerHTML.includes('aria-checked="true" data-action="ctx-insights-show"'));
  assert.ok(app.innerHTML.includes('Provider settings…'));
  await click('ctx-insights-show');assert.equal(stored.settings.showInsights,false);
  rightClick('provider','codex');await click('ctx-insights-show');assert.equal(stored.settings.showInsights,true);
  assert.equal(stored.settings.insightsPlacement,'bottom');
  rightClick('provider','codex');listeners.keydown({key:'Escape',preventDefault(){}});assert.ok(!app.innerHTML.includes('role="menu"'));
  rightClick('provider','codex');await click('ctx-settings','providers','codex');
  assert.equal(rightClick('blank'),false);
  assert.ok(app.innerHTML.includes('<nav class="provider-sidebar"'));assert.ok(app.innerHTML.includes('class="provider-settings-detail"'));assert.ok(app.innerHTML.includes('<legend>Accounts</legend>'));assert.ok(app.innerHTML.includes('data-plan="codex"'));assert.ok(!app.innerHTML.includes('data-plan="claude"'));
  assert.ok(!app.innerHTML.includes('data-value="accounts"'));
  await listeners.change({target:{id:'',value:'12',dataset:{renewal:'codex'}}});assert.equal(stored.settings.renewalDates.codex,'2000-01-12');
  await click('page','history');assert.equal(rightClick('blank'),false);
  await click('page','usage');assert.ok(app.innerHTML.includes('Subscription renewal'));assert.ok(!app.innerHTML.includes('marks on-pace usage'));
  await listeners.change({target:{id:'',value:'',dataset:{renewal:'codex'}}});assert.equal(stored.settings.renewalDates.codex,'');
  rightClick('provider','codex');assert.ok(app.innerHTML.includes('Use relative dates'));
  await click('ctx-relative-dates');assert.equal(stored.settings.relativeDates,true);assert.ok(app.innerHTML.includes('3 days left'));
  rightClick('provider','codex');await click('ctx-relative-dates');assert.equal(stored.settings.relativeDates,false);assert.ok(!app.innerHTML.includes('3 days left'));
  rightClick('provider','codex');await click('ctx-relative-dates');assert.ok(app.innerHTML.includes('3 days left'));
  await change('showProviderDetails',false);assert.ok(!app.innerHTML.includes('class="details"'));assert.ok(app.innerHTML.includes('class="meter"'));
  rightClick('provider','codex');await click('ctx-details');assert.equal(stored.settings.showProviderDetails,true);assert.ok(app.innerHTML.includes('class="details"'));
  stored.readings[0].plan='Plus';await change('relativeDates',true);await click('page','settings');await click('settings-tab','providers');await click('settings-provider','','codex');assert.ok(app.innerHTML.includes('<strong>Plus</strong>'));assert.ok(app.innerHTML.includes('Plan from ChatGPT / Codex'));assert.ok(app.innerHTML.includes('Custom plan name (optional)'));
  await listeners.change({target:{id:'',value:'Custom team',dataset:{plan:'codex'}}});assert.ok(app.innerHTML.includes('Use detected plan instead'));assert.ok(app.innerHTML.includes('<strong>Plus</strong>'));
  await click('clear-plan','','codex');assert.equal(stored.settings.plans.codex,'');assert.ok(app.innerHTML.includes('<strong>Plus</strong>'));
  await click('page','usage');
  await click('toggle-usage');assert.equal(stored.settings.showUsed,false);assert.ok(app.innerHTML.includes('aria-label="Show used usage"'));
  await click('toggle-usage');assert.equal(stored.settings.showUsed,true);assert.ok(app.innerHTML.includes('aria-label="Show remaining usage"'));
  await click('quick-add');assert.ok(app.innerHTML.includes('Continue to sign in'));assert.ok(app.innerHTML.includes('Account email'));assert.ok(app.innerHTML.includes('placeholder="you@example.com"'));assert.ok(app.innerHTML.includes('id="new-provider" value="codex"'));assert.ok(app.innerHTML.includes('id="new-email"'));
  formFields['#new-email']={value:'work@example.com'};formFields['#new-token']=null;formFields['[data-action="add"]']={disabled:true};formFields['#new-account-hint']={hidden:false};
  listeners.input({target:{id:'new-email'}});assert.equal(formFields['[data-action="add"]'].disabled,false);assert.equal(formFields['#new-account-hint'].hidden,true);
  formFields['#new-email'].value='';listeners.input({target:{id:'new-email'}});assert.equal(formFields['[data-action="add"]'].disabled,true);assert.equal(formFields['#new-account-hint'].hidden,false);

  await click('settings-provider','','amp');assert.ok(app.innerHTML.includes('id="new-provider" value="amp"'));assert.ok(app.innerHTML.includes('id="new-token"'));
  formFields['#new-provider']={value:'amp'};formFields['#new-email']={value:'user@example.invalid'};formFields['#new-token']={value:'temporary-test-value'};
  await click('add');
  assert.equal(submitted.token,'temporary-test-value');
  assert.equal(formFields['#new-token'].value,'');
  assert.ok(!app.innerHTML.includes('temporary-test-value'));
  await click('settings-provider','','claude');assert.ok(!app.innerHTML.includes('id="new-token"'));assert.ok(app.innerHTML.includes('data-plan="claude"'));
  await click('settings-tab','appearance');assert.ok(app.innerHTML.includes('Pulsar + Spectrum'));assert.ok(!app.innerHTML.includes('Provider Colors'));

  // Non-numeric chart values must not inject CSS properties into style attributes.
  stored.ampReports=[{id:'amp',start:new Date().toISOString(),cost:'10px;background:url(https://evil.invalid)',tokens:10,orbHours:1}];
  await click('page','history');
  assert.ok(app.innerHTML.includes('12-week peak intensity'));
  await click('history-range','26');
  assert.ok(app.innerHTML.includes('26-week peak intensity'));
  await click('provider','','amp');
  assert.ok(!app.innerHTML.includes('background:url'));
  assert.ok(app.innerHTML.includes('style="height:0px"'));

  // Keyboard shortcuts switch pages cleanly when not editing text.
  listeners.keydown({key:'3',preventDefault(){}});
  assert.ok(app.innerHTML.includes('Launch PULSARBAR at login'));
  listeners.keydown({key:'1',preventDefault(){}});
  assert.ok(app.innerHTML.includes('aria-label="PULSARBAR"'));


 } finally {globalThis.setInterval=originalInterval;delete globalThis.window;delete globalThis.document;}
});
