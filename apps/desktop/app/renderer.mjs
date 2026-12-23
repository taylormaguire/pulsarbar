import {providers,insights,pace,normalizeOrder,observedWeeks,renewalDateForAccount} from './core.mjs';
import './bridge.mjs';
const api=window.aiBar;
let state,page='usage',selectedProvider='claude',settingsTab='appearance',historyTab='all',historyRange=12,historyAccount='',historyWindow='',historySelectedWeek='',historyPayload=null,historyCacheKey='',historyNotice='',updateStatus=null,updateChecking=false,themeMenuOpen=false,contextMenu=null,settingsProvider='claude',addingAccount=false,stateSeq=0,historySeq=0,pendingRefresh=false,lastFocusBeforeMenu=null,lastRenderedHTML='',lastRenderedPage='';
const esc=value=>String(value??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const date=value=>value?new Date(value).toLocaleString([], {weekday:'short',month:'short',day:'numeric',hour:'numeric',minute:'2-digit',hour12:true}):'Unavailable';
const shortDate=value=>value?new Date(value).toLocaleDateString([],{month:'short',day:'numeric'}):'—';
function timeLeft(value){const seconds=(Date.parse(value)-Date.now())/1000;if(!(seconds>0))return 'Due now';const [n,u]=seconds>=86400?[Math.ceil(seconds/86400),'day']:seconds>=3600?[Math.ceil(seconds/3600),'hour']:[Math.max(1,Math.ceil(seconds/60)),'minute'];return n+' '+u+(n===1?'':'s')+' left';}
const detailDate=value=>state.settings.relativeDates?timeLeft(value):date(value);
const CURRENCIES={USD:{rate:1,locale:'en-US'},EUR:{rate:0.92,locale:'en-IE'},GBP:{rate:0.79,locale:'en-GB'},CAD:{rate:1.38,locale:'en-CA'},AUD:{rate:1.54,locale:'en-AU'},JPY:{rate:152,locale:'ja-JP'}};
const money=value=>{const code=CURRENCIES[state?.settings?.displayCurrency]?state.settings.displayCurrency:'USD';const cfg=CURRENCIES[code];const amt=Number(value)*cfg.rate;return amt.toLocaleString(cfg.locale,{style:'currency',currency:code,maximumFractionDigits:code==='JPY'?0:2});};
const fmtTokens=n=>n>=1e9?(n/1e9).toFixed(2)+'B':n>=1e6?(n/1e6).toFixed(1)+'M':n>=1000?Math.round(n/1000)+'k':String(n);
const fmtBytes=b=>b>=1048576?(b/1048576).toFixed(1)+' MB':b>=1024?Math.round(b/1024)+' KB':b+' B';
function countdown(value){const ms=Date.parse(value)-Date.now();if(!(ms>0))return 'Reset due';const m=Math.ceil(ms/60000);return 'in '+(m>=1440?Math.floor(m/1440)+'d '+Math.floor(m%1440/60)+'h':m>=60?Math.floor(m/60)+'h '+m%60+'m':m+'m');}
function icon(p){return '<img alt="" aria-hidden="true" src="assets/'+p.icon+'">';}
function tab(p,selected,badge=''){return '<button data-action="provider" data-id="'+p.id+'" data-provider="'+p.id+'" class="'+(selected?'active':'')+'" aria-pressed="'+selected+'">'+icon(p)+esc(p.name)+badge+'</button>';}
function accounts(){return normalizeOrder(state.settings.order).flatMap(id=>state.accounts.filter(a=>a.provider===id));}
function reading(a){const p=providers.find(p=>p.id===a.provider);const found=state.readings.find(r=>r.id===a.id);return {windows:[],credits:[],resets:[],...found,id:a.id,provider:a.provider,name:p.name,email:found?.email||a.email};}
function detail(label,value){return '<div class="line"><span>'+esc(label)+'</span><span>'+esc(value)+'</span></div>';}
function meter(w,r,alerts){
  const p=pace(w),alert=alerts.find(i=>i.account===r.id&&i.window===w.id),used=state.settings.showUsed,percent=Number.isFinite(w.used)?Math.min(100,Math.max(0,w.used)):0,value=used?percent:100-percent;
  const fetched=Date.parse(r.fetchedAt);
  const stale=r.error||!Number.isFinite(fetched)||Date.now()-fetched>3600000;
  const expected=Number.isFinite(p?.expected)?Math.min(100,Math.max(0,used?p.expected:100-p.expected)):null;
  const tick=!stale&&expected!=null?'<i class="tick" style="left:calc('+expected+'% - 1px)"></i>':'';
  const caption=stale?'Refresh needed':alert?.kind==='fast'&&p?.runout?'Runs out ~'+date(p.runout):w.resetsAt?'Resets '+countdown(w.resetsAt):w.resetDescription||'Reset time unavailable';
  const status=alert?.delta!=null?Math.abs(alert.delta)+' pts '+(alert.kind==='fast'?'ahead':'behind'):p&&!stale?'On track':'';
  return '<div class="meter" role="img" aria-label="'+esc(w.title+', '+Math.round(value)+' percent '+(used?'used':'left')+', '+caption+', '+status)+'"><div class="line"><span>'+esc(w.title)+'</span><strong>'+Math.round(value)+'%</strong></div><div class="track"><div class="fill" style="width:'+value+'%"></div>'+tick+'</div><div class="caption '+(alert?.kind||'')+'"><span>'+esc(caption)+'</span><span>'+esc(status)+'</span></div></div>';
}
function accountCard(a,alerts){
  const p=providers.find(p=>p.id===a.provider),r=reading(a);
  const rawPlan=state.settings.plans[a.id]||r.plan;const plan=typeof rawPlan==='string'&&rawPlan.trim()?rawPlan.trim()[0].toUpperCase()+rawPlan.trim().slice(1):null;
  let rows=(r.windows||[]).map(w=>detail(w.title.replace('Codex · Weekly','Weekly').replace('All models · Weekly','Weekly').replace(' · ',' ').replace('Weekly','weekly')+' reset',w.resetsAt?detailDate(w.resetsAt):w.resetDescription||'Unavailable')).join('');
  if(a.provider==='amp'){rows=(r.credits||[]).map(c=>detail(c.id==='personal'?'Workspace':c.title.startsWith('Workspace')?'Workspace':c.title,c.id==='personal'?'Personal':c.title.replace('Workspace · ',''))).join('')+detail('Shown as','Credit balance, not spend')+detail('Currency','USD');}
  else if(a.provider==='gemini')rows+=detail('Allowance','Separate Google quota');
  else {
    rows+=detail('Manual resets',r.resetCount==null?'Not reported':r.resetCount===0?'None available':r.resetCount+' available');
    rows+=(r.resets||[]).map((x,i)=>detail(x.title+' '+(i+1),x.expiresAt?state.settings.relativeDates?timeLeft(x.expiresAt):'Expires '+new Date(x.expiresAt).toLocaleDateString([],{month:'short',day:'numeric'})+' · '+Math.ceil((Date.parse(x.expiresAt)-Date.now())/86400000)+' days':'Expiry unavailable')).join('');
    rows+=(r.credits||[]).map(c=>detail(c.title,c.value+(c.enabled===false?' · Off':c.enabled===true?' · On':''))+(c.detail?detail('Details',c.detail):'')).join('');
  }
  const renewal=renewalDateForAccount(state.settings,a.id);rows=detail('Subscription renewal',renewal?(state.settings.relativeDates?timeLeft(renewal.date):renewal.date.toLocaleDateString([],{month:'short',day:'numeric',year:'numeric'})):'')+rows;
  const limits=a.provider==='amp'?'<div class="credit-grid">'+r.credits.map(c=>'<div class="credit"><span>'+esc(c.title)+'</span><strong>'+esc(c.value)+'</strong></div>').join('')+'</div>':r.windows.map(w=>meter(w,r,alerts)).join('');
  return '<article class="account-row" draggable="true" data-account="'+esc(a.id)+'" data-provider="'+p.id+'" style="--accent:'+p.color+'"><section class="info surface'+(state.settings.showProviderDetails===false?' header-only':'')+'"><div class="brand '+p.id+'"><span class="logo">'+icon(p)+'</span><div class="identity"><h2>'+esc(p.name)+'</h2><small title="'+esc(r.email)+'">'+esc(r.email||'Account email unavailable')+'</small></div>'+(plan?'<span class="pill" title="Account plan">'+esc(plan)+'</span>':'')+'</div>'+(state.settings.showProviderDetails===false?'':'<div class="details">'+rows+'</div>')+'</section><section class="limits surface">'+(limits||'<small>Waiting for a usage reading</small>')+(r.error?'<div class="notice">'+esc(r.error)+'</div>':'')+'<div class="line"><button data-action="connect" data-id="'+esc(a.id)+'">Connect</button><button class="icon-button" aria-label="Open '+esc(p.name)+' usage page" data-action="open" data-id="'+p.id+'">↗</button></div></section></article>';
}
function providerConnected(id){
  const known=new Set([...(state.recordedAccounts||[]),...(state.history||[]).map(s=>s.id)]);
  return state.accounts.some(a=>a.provider===id&&(known.has(a.id)||state.readings.some(r=>r.id===a.id&&((r.windows||[]).length||(r.credits||[]).length))));
}
function usageProviders(){
  return normalizeOrder(state.settings.order).filter(id=>state.accounts.some(a=>a.provider===id)&&((state.settings.activeProviders||[]).includes(id)||providerConnected(id)||state.accounts.some(a=>a.provider===id&&!a.primary)));
}

function usage(){
  const visible=usageProviders();
  if(!visible.includes(selectedProvider))selectedProvider=visible[0]||'';
  const alerts=insights(state.readings,state.settings),selected=state.settings.layout==='tabs';
  const dates=state.readings.map(r=>Date.parse(r.fetchedAt)).filter(Number.isFinite),age=dates.length?Math.max(0,Math.round((Date.now()-Math.min(...dates))/1000)):null;
  const summary=state.settings.showInsights===false?'':'<section class="insights surface">'+(alerts.length?['fast','unused'].map(kind=>'<div><h3 class="'+kind+'">'+(kind==='fast'?'↗ Moving too fast':'↘ Going unused')+'</h3>'+(alerts.filter(i=>i.kind===kind).map(i=>'<p>'+esc(i.title)+'</p><small>'+esc(i.detail)+'</small>').join('')||'<small>'+(kind==='fast'?'Nothing running hot':'Nothing going to waste')+'</small>')+'</div>').join(''):'<small>No limits running hot and nothing going unused.</small>')+'</section>';
  const tabs=selected?'<nav class="tabs" aria-label="Providers">'+visible.map(id=>{const p=providers.find(p=>p.id===id),items=alerts.filter(i=>i.provider===id);return tab(p,selectedProvider===id,items.length?'<i class="dot '+(items.some(i=>i.kind==='fast')?'fast':'')+'" role="img" aria-label="Usage insight available"></i>':'');}).join('')+'</nav>':'';
  const refreshing=Boolean(state.refreshing);
  const pinned=Boolean(state.pinned);
  const agents=state.localAgents?.hasActivity?state.localAgents:null;
  const cc=!agents&&state.claudeCode?.hasActivity?state.claudeCode:null;
  const best=state.bestHeadroom&&state.bestHeadroom.provider?state.bestHeadroom:null;
  const bestBadge=best?'<span class="pill" style="margin-left:6px">Most headroom: '+esc(best.providerName.split(' / ')[0])+' '+Math.round(best.headroomPercent)+'%</span>':'';
  const agentNames=[agents?.claudeCode?.hasActivity&&'Claude Code',agents?.codex?.hasActivity&&'Codex',agents?.geminiCli?.hasActivity&&'Gemini CLI',agents?.opencode?.hasActivity&&'OpenCode'].filter(Boolean);
  const ccRow=agents?'<section class="surface telemetry-strip" style="--accent:#D97757" title="Read locally from Claude Code, Codex CLI, Gemini CLI & OpenCode logs. Estimated API-equivalent value, not a charge."><div class="spacer"><strong>Local Agents · '+esc(agentNames.join(' + ')||'Local')+bestBadge+'</strong><small>24h: '+esc(agents.sessions24h)+' sess, '+esc(fmtTokens(agents.tokens24h))+' tok · 7d: '+esc(agents.sessions7d)+' sess, '+esc(fmtTokens(agents.tokens7d))+' tok'+(agents.cacheHitPercent7d!=null?' · '+Math.round(agents.cacheHitPercent7d)+'% cache':'')+'</small>'+(agents.topRepos7d?.length?'<div class="repo-pills">'+agents.topRepos7d.slice(0,3).map(r=>'<span class="repo-pill">'+esc(r.name)+' · '+esc(fmtTokens(r.totalTokens))+'</span>').join('')+'</div>':'')+'</div><div class="telemetry-val"><strong>'+esc(money(agents.estimatedApiEquivalent7dUsd))+'</strong><small>7d API equiv.</small></div></section>':cc?'<section class="surface telemetry-strip" style="--accent:#D97757" title="Local Claude Code transcripts (~/.claude/projects). Estimated API-equivalent value, not a charge."><div><strong>Claude Code · Local'+bestBadge+'</strong><small>24h: '+esc(cc.last24h.sessions)+' sess, '+esc(fmtTokens(cc.last24h.totalTokens))+' tok · 7d: '+esc(cc.last7d.sessions)+' sess, '+esc(fmtTokens(cc.last7d.totalTokens))+' tok'+(cc.last7d.cacheHitPercent!=null?' · '+Math.round(cc.last7d.cacheHitPercent)+'% cache':'')+'</small></div><div class="telemetry-val"><strong>'+esc(money(cc.last7d.estimatedApiEquivalentUsd))+'</strong><small>7d API equiv.</small></div></section>':'';
  const orSnap=state.openRouterConfigured&&(state.openRouter||state.openRouterError)?state.openRouter:null;
  const orRow=state.openRouterConfigured&&(orSnap||state.openRouterError)?'<section class="surface telemetry-strip"><div><strong>'+esc(orSnap?.label?'OpenRouter · '+orSnap.label:'OpenRouter API Credits')+'</strong><small>'+(orSnap?'Remaining: '+(orSnap.remainingUsd!=null?money(orSnap.remainingUsd):'No cap')+(orSnap.usageWeeklyUsd!=null?' · '+money(orSnap.usageWeeklyUsd)+' this wk':''):esc(state.openRouterError))+'</small></div>'+(orSnap?.usedPercent!=null?'<div class="telemetry-val"><strong>'+Math.round(orSnap.usedPercent)+'%</strong><small>used</small></div>':'')+'</section>':'';
  return '<header><div class="heading"><div class="brand-title"><h1 aria-label="PULSARBAR"><img class="brand-logo brand-logo-dark" src="assets/pulsarbar-logo.svg" alt="" aria-hidden="true"><img class="brand-logo brand-logo-light" src="assets/pulsarbar-logo-light.svg" alt="" aria-hidden="true"></h1></div></div><div class="segmented"><button data-action="layout" data-value="onePage" aria-pressed="'+(!selected)+'" class="'+(!selected?'active':'')+'">One page</button><button data-action="layout" data-value="tabs" aria-pressed="'+selected+'" class="'+(selected?'active':'')+'">Tabs</button></div></header>'+(state.settings.insightsPlacement==='bottom'?'':summary)+tabs+'<main class="scroll"><div class="cards">'+accounts().filter(a=>visible.includes(a.provider)&&(!selected||a.provider===selectedProvider)).map(a=>accountCard(a,alerts)).join('')+ccRow+orRow+(!visible.length?'<div class="empty">No connected providers.<br><button data-action="connect-accounts">Connect accounts</button></div>':'')+'</div></main>'+(state.settings.insightsPlacement==='bottom'?summary:'')+'<footer><button class="icon-button'+(refreshing?' spinning':'')+'" aria-label="'+(refreshing?'Refreshing usage…':'Refresh usage')+'" aria-busy="'+refreshing+'" title="'+(refreshing?'Refreshing…':'Refresh usage (Ctrl/⌘+R)')+'" data-action="refresh" '+(refreshing?'disabled':'')+'>↻</button><button class="icon-button" aria-label="History" title="History (2)" data-action="page" data-value="history">◷</button><button class="icon-button'+(pinned?' active':'')+'" aria-label="'+(pinned?'Unpin window':'Keep window floating on top')+'" aria-pressed="'+pinned+'" title="'+(pinned?'Pinned on top (click to unpin)':'Keep window floating on top')+'" data-action="toggle-pin">📌</button><button class="icon-button" aria-label="Settings" title="Settings (3)" data-action="page" data-value="settings">⚙</button><button class="icon-button" aria-label="Add account or provider" title="Add account or provider" data-action="quick-add"><svg width="18" height="18" viewBox="0 0 20 20" aria-hidden="true"><path d="M10 3v14M3 10h14" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round"/></svg></button>'+themeControl()+'<button class="icon-button" data-action="toggle-usage" title="'+(state.settings.showUsed?'Showing used · Switch to remaining (U)':'Showing remaining · Switch to used (U)')+'" aria-label="'+(state.settings.showUsed?'Show remaining usage':'Show used usage')+'"><svg width="18" height="18" viewBox="0 0 20 20" aria-hidden="true"><path d="M3 6h13m-3-3 3 3-3 3M17 14H4m3-3-3 3 3 3" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg></button><span class="spacer"></span><small class="update-status">'+(refreshing?'Refreshing providers…':age==null?'Waiting for usage readings':'Updated '+(age<60?age+'s':Math.floor(age/60)+'m')+' ago')+(alerts.length?' · '+alerts.length+' insights':'')+'</small><span class="spacer"></span><select class="footer-select" aria-label="Refresh interval" id="interval">'+[1,5,10,15,30].map(n=>'<option value="'+n+'" '+(state.settings.interval===n?'selected':'')+'>Auto · '+n+'m</option>').join('')+'</select><button data-action="quit">Quit</button></footer>';
}
const themes=[['omarchy','Omarchy'],['omarchyProviderColors','Omarchy + Spectrum'],['glass','Glass'],['flat','Flat'],['providerColors','Spectrum'],['providerColorsGlass','Spectrum + Glass'],['pulsar','Pulsar'],['pulsarProviderColors','Pulsar + Spectrum']];
function themePreview(id){return '<span class="theme-mini" data-theme="'+id+'" aria-hidden="true">'+['#D97757','#10A37F','#4F8EF7'].map((color,i)=>'<span class="mini-row" style="--provider:'+color+';--amount:'+([68,36,82][i])+'%"><span class="mini-identity"><i></i></span><span class="mini-limits"><i></i></span></span>').join('')+'</span>';}
function themeChooser(){return '<div class="theme-options" aria-label="Theme">'+themes.map(([id,name])=>'<button type="button" data-action="theme" data-value="'+id+'" aria-pressed="'+(state.settings.theme===id)+'" class="theme-option '+(state.settings.theme===id?'chosen':'')+'">'+themePreview(id)+'<span class="theme-option-label">'+name+'<span aria-hidden="true">'+(state.settings.theme===id?'✓':'')+'</span></span></button>').join('')+'</div>';}
function themeControl(){const name=themes.find(([id])=>id===state.settings.theme)?.[1]||'Theme';return '<div class="theme-menu"><button class="icon-button theme-trigger" data-action="theme-menu" aria-label="Theme: '+esc(name)+'" aria-expanded="'+themeMenuOpen+'"><svg width="18" height="18" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 3a9 9 0 1 0 0 18h1a2 2 0 0 0 1.4-3.4l-.3-.3a1.4 1.4 0 0 1 1-2.4H17a4 4 0 0 0 4-4c0-4.4-4-7.9-9-7.9Z" fill="none" stroke="currentColor" stroke-width="1.6"/><circle cx="7" cy="11" r="1.2" fill="currentColor"/><circle cx="10" cy="7" r="1.2" fill="currentColor"/><circle cx="15" cy="7.5" r="1.2" fill="currentColor"/><circle cx="18" cy="11" r="1.2" fill="currentColor"/></svg></button>'+(themeMenuOpen?'<div class="theme-popover" role="dialog" aria-label="Choose theme"><h3>Choose theme</h3>'+themeChooser()+'</div>':'')+'</div>';}

function pageHeader(title,extra=''){return '<header><button data-action="page" data-value="usage">‹ Usage</button><h1>'+title+'</h1><span class="spacer"></span>'+extra+'<button class="icon-button" data-action="page" data-value="'+(page==='settings'?'history':'settings')+'" aria-label="'+(page==='settings'?'History':'Settings')+'">'+(page==='settings'?'◷':'⚙')+'</button></header>';}
function settings(){
  const tabs='<nav class="tabs" aria-label="Settings sections">'+['appearance','insights','providers'].map(id=>'<button data-action="settings-tab" data-value="'+id+'" aria-pressed="'+(settingsTab===id)+'" class="'+(settingsTab===id?'active':'')+'">'+id[0].toUpperCase()+id.slice(1)+'</button>').join('')+'</nav>';
  let body='';
  if(settingsTab==='appearance'){
    const updText=!updateStatus?'PULSARBAR never checks for updates in the background.':updateStatus.status==='updateAvailable'?'Verified release v'+updateStatus.latest+' is available (SHA256SUMS checked).':updateStatus.status==='upToDate'?'Up to date (v'+updateStatus.current+').':updateStatus.status==='unconfigured'?'Running v'+(updateStatus.current||state.version||'0.6.0')+'. Public release repository not configured yet.':(updateStatus.message||'Update check unavailable.');
    const syncPath=state.settings.syncFolder||'';
    const syncRow='<div class="row"><span class="spacer"><strong>Multi-machine folder sync (zero-cloud)</strong><small style="display:block">'+esc(syncPath?(state.syncFolderStatus||syncPath):'Optional — pick a synced folder (Syncthing, Dropbox, iCloud) to auto-merge history.')+'</small></span>'+(syncPath?'<button data-action="sync-folder-now">Sync now</button><button data-action="clear-sync-folder">Clear</button>':'')+'<button data-action="choose-sync-folder">Choose folder…</button></div>';
    const cur=state.settings.displayCurrency||'USD';
    const budgetVal=state.settings.monthlyBudgetUsd!=null&&Number.isFinite(Number(state.settings.monthlyBudgetUsd))?String(state.settings.monthlyBudgetUsd):'';
    const currencyRow='<div class="row"><label class="spacer">Display currency<select id="displayCurrency">'+Object.keys(CURRENCIES).map(c=>'<option value="'+c+'" '+(cur===c?'selected':'')+'>'+c+'</option>').join('')+'</select></label><label class="spacer">Monthly AI budget (USD)<input id="monthlyBudgetUsd" type="number" min="0" max="100000" step="1" placeholder="e.g. 200" value="'+esc(budgetVal)+'"></label></div>';
    body='<fieldset><legend>General</legend><label>Show percentage used<input id="showUsed" type="checkbox" '+(state.settings.showUsed?'checked':'')+'></label><label>Show provider details<input id="showProviderDetails" type="checkbox" '+(state.settings.showProviderDetails!==false?'checked':'')+'></label><label>Use relative dates (for example, 5 days left)<input id="relativeDates" type="checkbox" '+(state.settings.relativeDates?'checked':'')+'></label><label>Launch PULSARBAR at login<input id="launchAtLogin" type="checkbox" '+(state.launchAtLogin?'checked':'')+'></label><small>Keeps 15-minute local history snapshots running automatically after you sign in.</small>'+currencyRow+syncRow+'<div class="row"><span class="spacer"><strong>Updates (manual check only)</strong><small style="display:block">'+esc(updText)+'</small></span>'+(updateStatus?.status==='updateAvailable'?'<button data-action="open-release">Open v'+esc(updateStatus.latest)+' ↗</button>':'')+'<button data-action="check-updates" '+(updateChecking?'disabled':'')+'>'+(updateChecking?'Checking…':'Check for updates')+'</button></div></fieldset><fieldset><legend>Theme</legend>'+themeChooser()+'<small>Glass uses translucent surfaces where the desktop compositor supports them. Native macOS Liquid Glass stays in the SwiftUI app.</small></fieldset>';
  }
  if(settingsTab==='insights')body='<fieldset><legend>Insights</legend><label>Show Insights on the usage page<input id="showInsights" type="checkbox" '+(state.settings.showInsights!==false?'checked':'')+'></label><label>Insights position<select id="insightsPlacement" '+(state.settings.showInsights===false?'disabled':'')+'><option value="top" '+(state.settings.insightsPlacement!=='bottom'?'selected':'')+'>Above providers</option><option value="bottom" '+(state.settings.insightsPlacement==='bottom'?'selected':'')+'>Below providers</option></select></label><small>Hiding the panel keeps pace indicators and the tray badge available.</small>'+[['ahead','Moving too fast: points ahead'],['behind','Going unused: points behind'],['minimumElapsed','Minimum elapsed window (%)']].map(([id,name])=>'<label>'+name+'<input type="number" id="'+id+'" min="1" max="100" value="'+esc(state.settings[id])+'"></label>').join('')+'<label>Show menu bar / tray insight badge<input type="checkbox" id="badge" '+(state.settings.badge?'checked':'')+'></label></fieldset><fieldset><legend>Notifications</legend><label>Enable local OS notifications<input type="checkbox" id="alertsEnabled" '+(state.settings.alertsEnabled?'checked':'')+'></label><label>Warn threshold (%)<input type="number" id="alertsWarnThreshold" min="50" max="95" step="5" value="'+esc(state.settings.alertsWarnThreshold??85)+'" '+(state.settings.alertsEnabled?'':'disabled')+'></label><label>Notify when a depleted limit resets<input type="checkbox" id="alertsNotifyOnReset" '+(state.settings.alertsNotifyOnReset!==false?'checked':'')+' '+(state.settings.alertsEnabled?'':'disabled')+'></label><label>Notify before manual resets expire (48h)<input type="checkbox" id="alertsNotifyOnExpiring" '+(state.settings.alertsNotifyOnExpiring!==false?'checked':'')+' '+(state.settings.alertsEnabled?'':'disabled')+'></label><label>Quiet hours (silence overnight alerts)<input type="checkbox" id="alertsQuietEnabled" '+(state.settings.alertsQuietEnabled?'checked':'')+' '+(state.settings.alertsEnabled?'':'disabled')+'></label>'+(state.settings.alertsQuietEnabled?'<div class="row"><label class="spacer">From hour (0–23)<input type="number" id="alertsQuietStart" min="0" max="23" value="'+esc(state.settings.alertsQuietStart??22)+'" '+(state.settings.alertsEnabled?'':'disabled')+'></label><label class="spacer">Until hour (0–23)<input type="number" id="alertsQuietEnd" min="0" max="23" value="'+esc(state.settings.alertsQuietEnd??8)+'" '+(state.settings.alertsEnabled?'':'disabled')+'></label></div>':'')+'<small>Notifications run strictly locally and deduplicate once per quota reset cycle.</small></fieldset>';
  if(settingsTab==='accounts')settingsTab='providers';
  if(settingsTab==='providers')body=providerSettingsPanel();
  return pageHeader('Settings')+tabs+'<main class="'+(settingsTab==='providers'?'settings-panel providers-settings-layout':'scroll settings-panel')+'">'+body+'</main>';
}
function providerSettingsPanel(){
  const order=normalizeOrder(state.settings.order);
  const provider=providers.find(p=>p.id===settingsProvider)||providers[0],id=provider.id,index=order.indexOf(id);
  const list=accounts().filter(a=>a.provider===id);
  const selector='<nav class="provider-sidebar" aria-label="Choose provider">'+order.map(name=>{const p=providers.find(p=>p.id===name);return '<button data-action="settings-provider" data-id="'+name+'" class="'+(id===name?'active':'')+'" aria-pressed="'+(id===name)+'" data-provider="'+name+'">'+icon(p)+esc(p.name)+'</button>';}).join('')+'</nav>';
  const header='<fieldset><div class="row"><span class="settings-provider-logo">'+icon(provider)+'</span><span class="spacer"><h2>'+esc(provider.name)+'</h2><small>'+(providerConnected(id)?'Connected':'Not connected')+'</small></span><button data-action="move" data-id="'+id+'" data-value="-1" aria-label="Move '+esc(provider.name)+' up" '+(index===0?'disabled':'')+'>↑</button><button data-action="move" data-id="'+id+'" data-value="1" aria-label="Move '+esc(provider.name)+' down" '+(index===order.length-1?'disabled':'')+'>↓</button></div></fieldset>';
  const accountRows=list.map(a=>{
    const reportedPlan=reading(a).plan,detected=typeof reportedPlan==='string'?reportedPlan.trim():'',override=state.settings.plans[a.id]||'';
    const reported=detected?'<div class="detected-plan"><div><small>Plan from '+esc(provider.name)+'</small><strong>'+esc(detected[0].toUpperCase()+detected.slice(1))+'</strong></div><small>✓ Automatic</small></div>':'';
    const costVal=state.settings.monthlyCosts?.[a.id];
    const auto=renewalDateForAccount(state.settings,a.id);
    return '<div class="settings-account"><div class="account-identity">'+esc(reading(a).email||'Account email unavailable')+'<small>'+(a.primary?'Primary account':'Additional account')+'</small></div><button data-action="connect" data-id="'+esc(a.id)+'">Connect</button>'+reported+'<div class="settings-plan"><label>Custom plan name (optional)<input aria-label="Custom plan name for '+esc(a.provider)+'" data-plan="'+esc(a.id)+'" value="'+esc(override)+'" placeholder="Leave blank to use the provider’s plan"></label>'+(override?'<button type="button" data-action="clear-plan" data-id="'+esc(a.id)+'">Use detected plan instead</button>':'')+'</div><label class="settings-renewal">Monthly plan cost (USD, optional)<input type="number" min="0" max="100000" step="1" placeholder="e.g. 20" aria-label="Monthly plan cost in USD" data-monthly-cost="'+esc(a.id)+'" value="'+esc(costVal!=null?costVal:'')+'"><small>Optional — rolled up with AMP spend on the History overview.</small></label><label class="settings-renewal">'+(auto?.source==='service'?'<small>From service: '+esc(auto.date.toLocaleDateString())+'</small>':'')+'Manual monthly renewal fallback<input type="number" min="1" max="31" placeholder="Day" aria-label="Monthly billing day" data-renewal="'+esc(a.id)+'" value="'+esc(state.settings.renewalDates?.[a.id]?Number(state.settings.renewalDates[a.id].slice(8,10)):'')+'"><small>Service dates take priority · repeats monthly on this day · shorter months use their last day</small></label></div>';
  }).join('');
  const help=id==='amp'?'Your token is stored in the system credential store.':id==='claude'||id==='grok'?'A sign-in window will open. Use the email below; your other accounts stay connected.':id==='codex'?'Your browser will open to sign in to this ChatGPT account.':'Antigravity opens in Terminal. Sign in using this email, then return here.';
  const add='<fieldset><legend>Add another '+esc(provider.name)+' account</legend>'+(addingAccount?'<div class="add-account-fields"><input type="hidden" id="new-provider" value="'+id+'"><label>Account email<input type="email" id="new-email" placeholder="you@example.com" autocomplete="off"></label>'+(id==='amp'?'<label>AMP access token<input type="password" id="new-token" placeholder="Paste your AMP access token" autocomplete="off"></label><button data-action="open" data-id="amp">Open AMP settings to create a token ↗</button>':'')+'<small>'+help+'</small><div class="row"><button class="primary-action" data-action="add" disabled>'+(id==='amp'?'Connect AMP account':'Continue to sign in')+'</button><button data-action="toggle-add-account">Cancel</button></div><small id="new-account-hint">Enter an email address'+(id==='amp'?' and access token':'')+' to continue.</small></div>':'<small>Keep work and personal accounts connected at the same time.</small><button class="primary-action add-account-toggle" data-action="toggle-add-account" aria-expanded="false">＋ Add '+esc(provider.name)+' account</button>')+'</fieldset>';
  const cli=['codex','gemini','amp'].includes(id)?'<fieldset><legend>CLI connection</legend><div class="row"><span class="spacer notice">'+esc(state.settings.commands[id]||'Find signed-in CLI on PATH')+'</span><button data-action="choose-cli" data-id="'+id+'">Choose executable…</button></div></fieldset>':'';
  const orBox='<fieldset><legend>API Credit Watch (OpenRouter)</legend>'+(state.openRouterConfigured?'<div class="row"><span class="spacer"><strong>'+esc(state.openRouter?.label||'OpenRouter key saved')+'</strong><small style="display:block">'+(state.openRouter?'Remaining: '+(state.openRouter.remainingUsd!=null?money(state.openRouter.remainingUsd):'No cap'):esc(state.openRouterError||'Stored in OS credential store'))+'</small></span><button data-action="remove-openrouter">Remove</button></div>':'<small>Optional — track OpenRouter API key credit limits alongside subscriptions. Stored only in your OS credential store.</small><div class="row"><input type="password" id="openrouter-key" placeholder="sk-or-v1-…" autocomplete="off" class="spacer"><button data-action="save-openrouter">Save key</button></div>')+'</fieldset>';
  return selector+'<section class="provider-settings-detail" style="--accent:'+provider.color+'" aria-label="'+esc(provider.name)+' settings">'+header+'<fieldset><legend>Accounts</legend>'+(accountRows||'<small>No accounts yet.</small>')+'</fieldset>'+add+cli+orBox+'</section>';
}

// Local fallback aggregation for offline/test harness environments without Rust history RPCs.
function localMondayMs(ts){const d=new Date(ts);d.setHours(0,0,0,0);d.setDate(d.getDate()-(d.getDay()+6)%7);return d.getTime();}
function localWeeksList(count){
  const monday=new Date(localMondayMs(Date.now()));
  const out=[];
  for(let i=0;i<count;i++){const s=new Date(monday);s.setDate(s.getDate()-i*7);const e=new Date(s);e.setDate(e.getDate()+7);out.push({start:s.toISOString(),end:e.toISOString(),startMs:s.getTime(),endMs:e.getTime()});}
  return out;
}
function localArchiveWindows(accountId){
  const map=new Map();
  for(const s of state.history||[]){if(s.id!==accountId)continue;for(const w of s.windows||[])if(w.id&&w.title)map.set(w.id,w.title);}
  const r=state.readings.find(x=>x.id===accountId);
  for(const w of r?.windows||[])if(w.id&&w.title&&!map.has(w.id))map.set(w.id,w.title);
  return [...map.entries()].map(([id,title])=>({id,title})).sort((a,b)=>{const aw=/weekly/i.test(a.title),bw=/weekly/i.test(b.title);return aw!==bw?(aw?-1:1):a.title.localeCompare(b.title);});
}
function buildLocalOverview(count){
  const desc=localWeeksList(count),asc=[...desc].reverse(),curMs=desc[0]?.startMs;
  const rows=[];let trackedSeries=0,ampSpend=0,ampCount=0,subMonthly=0;
  for(const a of accounts()){
    const p=providers.find(x=>x.id===a.provider),r=reading(a);
    const mc=Number(state.settings.monthlyCosts?.[a.id]);
    const monthlyCost=Number.isFinite(mc)&&mc>0?mc:null;
    if(monthlyCost)subMonthly+=monthlyCost;
    if(a.provider==='amp'){
      const byStart=new Map();
      for(const rep of state.ampReports||[]){if(rep.id!==a.id)continue;const ts=Date.parse(rep.start);if(Number.isFinite(ts))byStart.set(localMondayMs(ts),rep);}
      const costs=desc.map(w=>Number(byStart.get(w.startMs)?.cost)).filter(n=>Number.isFinite(n)&&n>=0);
      if(!costs.length&&!a.primary)continue;
      if(costs.length)trackedSeries++;
      const maxC=Math.max(1,...costs);
      ampSpend+=costs.reduce((s,x)=>s+x,0);ampCount+=costs.length;
      const cells=asc.map(w=>{const rep=byStart.get(w.startMs);const raw=rep?.cost;const c=raw==null||raw===''?NaN:Number(raw);const ok=Number.isFinite(c)&&c>=0;return {start:w.start,intensity:ok?Math.max(0.08,Math.min(1,c/maxC)):null,value:ok?c:null,displayValue:ok?money(c):'Not recorded',sampleCount:rep?1:0,isPartial:w.startMs===curMs};});
      rows.push({accountId:a.id,provider:a.provider,providerName:p.name,accountLabel:r.email||'Primary account',metricTitle:'Recorded cost',peakLabel:costs.length?money(Math.max(...costs)):'—',averageLabel:costs.length?money(costs.reduce((s,x)=>s+x,0)/costs.length)+'/wk':null,wowLabel:null,monthlyCost,recordedWeeks:costs.length,cells});
    } else {
      const wins=localArchiveWindows(a.id),chosen=wins[0];
      const obs=chosen?observedWeeks(state.history,a.id,chosen.id,Date.now(),count):[];
      const byStart=new Map(obs.filter(o=>o.peak!=null).map(o=>[localMondayMs(Date.parse(o.start)),o]));
      if(!byStart.size&&!a.primary)continue;
      if(byStart.size)trackedSeries++;
      const peaks=[...byStart.values()].map(o=>o.peak);
      const cells=asc.map(w=>{const o=byStart.get(w.startMs);return {start:w.start,intensity:o?Math.max(0.06,Math.min(1,o.peak/100)):null,value:o?o.peak:null,displayValue:o?Math.round(o.peak)+'%':'Not recorded',sampleCount:o?.count||0,isPartial:w.startMs===curMs};});
      rows.push({accountId:a.id,provider:a.provider,providerName:p.name,accountLabel:r.email||'Primary account',metricTitle:chosen?.title||'Weekly peak',peakLabel:peaks.length?Math.round(Math.max(...peaks))+'%':'—',averageLabel:peaks.length?'avg '+Math.round(peaks.reduce((s,x)=>s+x,0)/peaks.length)+'%':null,wowLabel:null,monthlyCost,recordedWeeks:byStart.size,cells});
    }
  }
  const ampMonthlyRunRate=ampCount?(ampSpend/ampCount)*4.33:0;
  return {rangeWeeks:count,weeks:asc.map(w=>w.start),rows,summary:{samples:(state.history||[]).length,trackedSeries,totalSeries:rows.length,ampSpend:ampCount?ampSpend:null,ampReports:ampCount,subscriptionMonthly:subMonthly>0?subMonthly:null,ampMonthlyRunRate:ampCount?ampMonthlyRunRate:null,estimatedMonthlySpend:subMonthly>0?subMonthly+ampMonthlyRunRate:null},meta:state.historyMeta||{samples:(state.history||[]).length,ampReports:(state.ampReports||[]).length}};
}
function buildLocalDetail(account,windowId,count){
  const desc=localWeeksList(count),asc=[...desc].reverse(),curMs=desc[0]?.startMs;
  if(account.provider==='amp'){
    const byStart=new Map();
    for(const rep of state.ampReports||[]){if(rep.id!==account.id)continue;const ts=Date.parse(rep.start);if(Number.isFinite(ts))byStart.set(localMondayMs(ts),rep);}
    const weeks=asc.map(w=>{const rep=byStart.get(w.startMs);const raw=rep?.cost;const c=raw==null||raw===''?NaN:Number(raw);const ok=Number.isFinite(c)&&c>=0;const t=rep?.tokens!=null&&Number.isFinite(Number(rep.tokens))?Number(rep.tokens):null;const o=rep?.orbHours!=null&&Number.isFinite(Number(rep.orbHours))?Number(rep.orbHours):null;return {start:w.start,end:w.end,cost:ok?c:null,tokens:t,orbHours:o,isPartial:w.startMs===curMs,isCurrent:w.startMs===curMs};});
    const costs=weeks.map(w=>w.cost).filter(c=>c!=null);
    return {accountId:account.id,provider:'amp',rangeWeeks:count,windows:[],windowId:'',weeks,metrics:{wowDelta:null,average:costs.length?costs.reduce((s,x)=>s+x,0)/costs.length:null,peak:costs.length?Math.max(...costs):null,recordedWeeks:costs.length,totalCost:costs.length?costs.reduce((s,x)=>s+x,0):null,totalTokens:null,totalOrbHours:null},burnCurve:null,latestCredits:[],meta:state.historyMeta||{samples:(state.history||[]).length}};
  }
  const windows=localArchiveWindows(account.id);
  const wid=windows.some(w=>w.id===windowId)?windowId:windows[0]?.id||'';
  const obs=wid?observedWeeks(state.history,account.id,wid,Date.now(),count).reverse():asc.map(w=>({start:w.start,end:w.end,peak:null,count:0,resetDrops:0,firstReading:null,lastReading:null,latestCredits:[]}));
  const weeks=obs.map(w=>({...w,isPartial:localMondayMs(Date.parse(w.start))===curMs,isCurrent:localMondayMs(Date.parse(w.start))===curMs}));
  const rec=weeks.filter(w=>w.peak!=null);
  const peaks=rec.map(w=>w.peak);
  const latest=[...rec].reverse()[0];
  return {accountId:account.id,provider:account.provider,rangeWeeks:count,windows,windowId:wid,weeks,metrics:{wowDelta:null,average:peaks.length?peaks.reduce((s,x)=>s+x,0)/peaks.length:null,peak:peaks.length?Math.max(...peaks):null,recordedWeeks:rec.length,highPressureWeeks:rec.filter(w=>w.peak>=90).length,limitHitWeeks:rec.filter(w=>w.peak>=100).length,totalResets:rec.reduce((s,w)=>s+(w.resetDrops||0),0)},burnCurve:null,latestCredits:latest?.latestCredits||[],latestReadingAt:latest?.lastReading||null,meta:state.historyMeta||{samples:(state.history||[]).length}};
}

function desiredHistoryKey(){
  const rev=state?.historyMeta?.revision??0;
  return [historyTab,historyAccount,historyWindow,historyRange,historySelectedWeek,rev].join('|');
}
async function ensureHistoryLoaded(force=false){
  if(!state||page!=='history')return;
  const list=accounts();
  if(!list.length)return;
  if(historyTab!=='all'){
    if(!list.some(a=>a.id===historyAccount&&a.provider===historyTab)){
      historyAccount=list.find(a=>a.provider===historyTab)?.id||list[0]?.id||'';
      historyWindow='';historySelectedWeek='';
    }
  }
  const key=desiredHistoryKey();
  if(!force&&historyCacheKey===key&&historyPayload)return;
  const seq=++historySeq;
  try{
    let res=null;
    if(historyTab==='all'&&api.historyOverview){
      const raw=await api.historyOverview(historyRange);
      if(raw&&Array.isArray(raw.rows))res=raw;
    }else if(historyTab!=='all'&&historyAccount&&api.historyDetail){
      const raw=await api.historyDetail(historyAccount,historyWindow,historyRange,historySelectedWeek);
      if(raw&&Array.isArray(raw.weeks))res=raw;
    }
    if(seq!==historySeq)return;
    if(res){
      historyPayload=res;
      if(res.windowId&&res.windowId!==historyWindow)historyWindow=res.windowId;
      historyCacheKey=desiredHistoryKey();
      render();
    }
  }catch{}
}

function kpi(title,value,sub,tone=''){
  return '<div class="kpi-card"><span>'+esc(title)+'</span><strong class="'+tone+'">'+esc(value)+'</strong><small>'+esc(sub)+'</small></div>';
}
function burnCurveHTML(curve,color,recordedWeeks){
  if(!curve||!Array.isArray(curve.points)||curve.points.length<2)return '';
  const W=660,H=108,padT=8,padB=18,plotH=H-padT-padB;
  const pts=curve.points.map(pt=>{
    const x=Math.max(0,Math.min(1,Number(pt.offset)||0))*W;
    const u=Math.max(0,Math.min(100,Number(pt.used)||0));
    const y=padT+(1-u/100)*plotH;
    return {x:x.toFixed(1),y:y.toFixed(1),drop:Boolean(pt.isResetDrop),used:u};
  });
  const line=pts.map(p=>p.x+','+p.y).join(' ');
  const area=pts[0].x+','+(padT+plotH)+' '+line+' '+pts[pts.length-1].x+','+(padT+plotH);
  const drops=pts.filter(p=>p.drop).map(p=>'<circle cx="'+p.x+'" cy="'+p.y+'" r="3.5" fill="var(--warn)" stroke="var(--card)" stroke-width="1.2"/>').join('');
  const days=['Mon','Tue','Wed','Thu','Fri','Sat','Sun'];
  const dayMarks=days.map((d,i)=>'<text x="'+(i/6*(W-24)+12).toFixed(1)+'" y="'+(H-2)+'" fill="var(--muted)" font-size="9.5" text-anchor="middle">'+d+'</text>').join('');
  const idx=recordedWeeks.findIndex(w=>w.start===curve.weekStart);
  const older=idx>0?recordedWeeks[idx-1].start:'';
  const newer=idx>=0&&idx<recordedWeeks.length-1?recordedWeeks[idx+1].start:'';
  return '<section class="surface history-card"><div class="history-card-head"><div><h2>Burn curve · Week of '+esc(shortDate(curve.weekStart))+'</h2><small>'+esc(curve.count+' sampled snapshots · peak '+Math.round(curve.peak)+'% · '+curve.resetDrops+' reset drop'+(curve.resetDrops===1?'':'s'))+'</small></div><div class="burn-nav"><button data-action="history-week" data-value="'+esc(older)+'" aria-label="Older recorded week" '+(older?'':'disabled')+'>‹</button><button data-action="history-week" data-value="'+esc(newer)+'" aria-label="Newer recorded week" '+(newer?'':'disabled')+'>›</button></div></div><svg class="burn-svg" viewBox="0 0 '+W+' '+H+'" role="img" aria-label="Intra-week usage burn curve"><line x1="0" y1="'+padT+'" x2="'+W+'" y2="'+padT+'" stroke="var(--border)" stroke-dasharray="3 3"/><line x1="0" y1="'+(padT+plotH/2).toFixed(1)+'" x2="'+W+'" y2="'+(padT+plotH/2).toFixed(1)+'" stroke="var(--border)" stroke-dasharray="3 3"/><line x1="0" y1="'+(padT+plotH)+'" x2="'+W+'" y2="'+(padT+plotH)+'" stroke="var(--border)"/><polygon points="'+area+'" fill="'+color+'" fill-opacity="0.16"/><polyline points="'+line+'" fill="none" stroke="'+color+'" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>'+drops+dayMarks+'</svg></section>';
}

function historyPage(){
  const list=accounts();
  const rangeControls='<div class="history-toolbar"><div class="range-pills" role="group" aria-label="History range">'+[8,12,26].map(n=>'<button data-action="history-range" data-value="'+n+'" aria-pressed="'+(historyRange===n)+'" class="'+(historyRange===n?'active':'')+'">'+n+'W</button>').join('')+'</div><button data-action="copy-digest" title="Copy Weekly Markdown Digest">Digest</button><button data-action="export-ics" title="Export resets &amp; renewals calendar (.ics)">.ics</button><button data-action="export-history" data-value="csv" title="Export CSV">CSV</button><button data-action="export-history" data-value="json" title="Export sanitized JSON">JSON</button><button data-action="import-history-file" title="Import & merge another PULSARBAR JSON archive">Import</button><button class="icon-button" data-action="reveal-history" aria-label="Reveal local history folder" title="Reveal local history folder">📁</button></div>';
  if(!list.length)return pageHeader('History',rangeControls)+'<main class="scroll"><div class="empty">No accounts available.</div></main>';
  const providerTabs='<nav class="tabs" aria-label="History providers"><button data-action="history-tab" data-value="all" class="'+(historyTab==='all'?'active':'')+'" aria-pressed="'+(historyTab==='all')+'">All</button>'+normalizeOrder(state.settings.order).map(id=>tab(providers.find(p=>p.id===id),historyTab===id)).join('')+'</nav>';
  const meta=historyPayload?.meta||state.historyMeta||{samples:(state.history||[]).length};
  const metaParts=[Number(meta.samples||0).toLocaleString()+' snapshots',meta.bytes?fmtBytes(Number(meta.bytes)):null,meta.earliest?'since '+shortDate(meta.earliest):null].filter(Boolean);
  const footer='<div class="history-footer"><small>Usage summaries stay on this device. Time offline is never inferred.</small><small>'+esc(metaParts.join(' · '))+'</small></div>'+(historyNotice?'<div class="export-toast">'+esc(historyNotice)+'</div>':'');

  if(historyTab==='all'){
    const data=(historyPayload&&Array.isArray(historyPayload.rows)&&historyPayload.rangeWeeks===historyRange)?historyPayload:buildLocalOverview(historyRange);
    const sum=data.summary||{};
    const budgetCap=Number(state.settings.monthlyBudgetUsd);
    const estSpend=sum.estimatedMonthlySpend!=null?Number(sum.estimatedMonthlySpend):0;
    const fourthKpi=(sum.estimatedMonthlySpend!=null||budgetCap>0)?kpi('Est. monthly spend',money(estSpend),budgetCap>0?(estSpend>budgetCap?'Over '+money(budgetCap)+' cap':Math.round((estSpend/budgetCap)*100)+'% of '+money(budgetCap)+' budget'):(sum.ampMonthlyRunRate?'Plans '+money(sum.subscriptionMonthly)+' + AMP ~'+money(sum.ampMonthlyRunRate):'Configured plan costs'),budgetCap>0&&estSpend>budgetCap?'fast':''):sum.ampSpend!=null?kpi('AMP spend ('+historyRange+'W)',money(sum.ampSpend),(sum.ampReports||0)+' wk reports'):kpi('Retention','26 weeks','Local JSON archive');
    const kpis='<div class="history-kpis">'+kpi('Range',historyRange+' weeks','Monday – Sunday')+kpi('Tracked series',(sum.trackedSeries??0)+' / '+(sum.totalSeries??data.rows.length),'Providers with data')+kpi('Local snapshots',Number(sum.samples??0).toLocaleString(),'15m · reset-safe')+fourthKpi+'</div>';
    const weeks=data.weeks||[];
    const oldest=weeks[0]?shortDate(weeks[0]):'';
    const mid=weeks.length>2?shortDate(weeks[Math.floor(weeks.length/2)]):'';
    const rowsHTML=(data.rows||[]).map(row=>{
      const p=providers.find(x=>x.id===row.provider)||providers[0];
      const multi=state.accounts.filter(a=>a.provider===row.provider).length>1;
      const costPrefix=row.monthlyCost!=null&&Number.isFinite(Number(row.monthlyCost))?money(Number(row.monthlyCost))+'/mo · ':'';
      const sub=multi?row.accountLabel:(costPrefix+(row.wowLabel||row.averageLabel||row.metricTitle));
      const cells=(row.cells||[]).map(c=>{
        const alpha=c.intensity!=null&&Number.isFinite(Number(c.intensity))?(0.18+Math.max(0,Math.min(1,Number(c.intensity)))*0.82).toFixed(2):null;
        const cls='heatmap-cell'+(alpha==null?' empty':'')+(c.isPartial&&alpha!=null?' partial':'');
        const tip=row.providerName+' · Week of '+shortDate(c.start)+(c.isPartial?' (so far)':'')+': '+c.displayValue+(c.sampleCount>0&&row.provider!=='amp'?' · '+c.sampleCount+' readings':'');
        return '<span class="'+cls+'"'+(alpha!=null?' style="--cell-alpha:'+alpha+'"':'')+' title="'+esc(tip)+'"></span>';
      }).join('');
      return '<button type="button" class="heatmap-row" data-action="history-drill" data-id="'+esc(row.accountId)+'" data-value="'+esc(row.provider)+'" style="--accent:'+p.color+'"><div class="heatmap-brand"><span class="logo '+p.id+'">'+icon(p)+'</span><div class="heatmap-brand-text"><strong>'+esc(p.name.split(' / ')[0])+'</strong><small>'+esc(sub)+'</small></div></div><div class="heatmap-cells'+(historyRange>=26?' dense':'')+'" style="--cols:'+historyRange+'">'+cells+'</div><div class="heatmap-peak"><strong>'+esc(row.peakLabel)+'</strong><small>peak</small></div></button>';
    }).join('');
    const roiList=Array.isArray(data.rightSizing)?data.rightSizing:[];
    const rhythm=data.burnRhythm&&Array.isArray(data.burnRhythm.weekdayShares)?data.burnRhythm:null;
    const roiCard=roiList.length?'<section class="surface history-card"><div class="history-card-head"><h2>Plan right-sizing</h2><span class="history-badge">ROI</span></div><div class="roi-list">'+roiList.slice(0,4).map(s=>'<button type="button" class="roi-row" data-action="history-drill" data-id="'+esc(s.accountId)+'" data-value="'+esc(s.provider)+'"><span class="roi-dot '+esc(s.kind)+'"></span><span><strong>'+esc(s.providerName)+' · '+esc(s.headline)+'</strong><small>'+esc(s.detail)+'</small></span></button>').join('')+'</div></section>':'';
    const dayLabels=['M','T','W','T','F','S','S'];
    const rhythmCard=rhythm?'<section class="surface history-card"><div class="history-card-head"><div><h2>Burn rhythm</h2><small>Peak burn: '+esc(rhythm.peakDaysLabel)+' · '+esc(rhythm.peakWindowLabel)+'</small></div><span class="history-badge">'+esc(rhythm.sampleIntervals)+' deltas</span></div><div class="rhythm-bars">'+rhythm.weekdayShares.slice(0,7).map((sh,i)=>'<div class="rhythm-col"><div class="rhythm-bar'+(sh>=0.65?' hot':'')+'" style="height:'+Math.max(6,Math.round(sh*44))+'px"></div><small>'+dayLabels[i]+'</small></div>').join('')+'</div></section>':'';
    const insightGrid=(roiCard||rhythmCard)?'<div class="history-split">'+roiCard+rhythmCard+'</div>':'';
    const upcoming=Array.isArray(state.upcomingEvents)?state.upcomingEvents:[];
    const upcomingCard=upcoming.length?'<section class="surface history-card"><div class="history-card-head"><div><h2>Upcoming resets &amp; renewals</h2><small>Next quota refills, expiring manual reset vouchers, and billing dates.</small></div><button data-action="export-ics">Export .ics</button></div><div class="timeline-list">'+upcoming.slice(0,6).map(ev=>'<div class="timeline-row"><span><strong>'+esc(ev.title)+'</strong> <span class="history-badge">'+esc(ev.badge)+'</span></span><small>'+esc(ev.detail)+' · '+esc(shortDate(ev.date))+'</small></div>').join('')+'</div></section>':'';
    const repos=Array.isArray(state.localAgents?.topRepos7d)?state.localAgents.topRepos7d:[];
    const maxRepoTok=Math.max(1,...repos.map(r=>Number(r.totalTokens)||0));
    const reposCard=repos.length?'<section class="surface history-card"><div class="history-card-head"><div><h2>Top local coding projects (7d)</h2><small>Combined Claude Code &amp; Codex CLI tokens by repository folder name.</small></div><span class="history-badge">'+esc(money(state.localAgents.estimatedApiEquivalent7dUsd||0))+'</span></div><div class="timeline-list">'+repos.slice(0,6).map(r=>'<div class="repo-bar-row"><code class="repo-name">'+esc(r.name)+'</code><div class="repo-track"><div class="repo-fill" style="width:'+Math.max(3,Math.round(((Number(r.totalTokens)||0)/maxRepoTok)*100))+'%"></div></div><small>'+esc(fmtTokens(r.totalTokens))+' · '+esc(money(r.estimatedApiEquivalentUsd||0))+'</small></div>').join('')+'</div></section>':'';
    return pageHeader('History',rangeControls)+providerTabs+'<main class="scroll history-scroll">'+kpis+'<section class="surface history-card"><div class="history-card-head"><div><h2>'+historyRange+'-week peak intensity</h2><small>Each cell shows a calendar week’s highest observed quota or AMP spend. Offline gaps stay blank.</small></div><span class="history-badge">LOCAL JSON · 26W</span></div><div class="heatmap-rows">'+rowsHTML+'</div><div class="heatmap-axis"><span>'+esc(oldest)+'</span><span>'+esc(mid)+'</span><span>This week</span></div><small>Hover any cell for exact readings · Click a provider row for full charts and burn curves.</small></section>'+insightGrid+upcomingCard+reposCard+'</main>'+footer;
  }

  const providerAccounts=list.filter(a=>a.provider===historyTab);
  if(!providerAccounts.some(a=>a.id===historyAccount))historyAccount=providerAccounts[0]?.id||list[0]?.id;
  const account=list.find(a=>a.id===historyAccount)||list[0];
  const p=providers.find(x=>x.id===account.provider)||providers[0];
  const detail=(historyPayload&&Array.isArray(historyPayload.weeks)&&historyPayload.accountId===account.id&&historyPayload.rangeWeeks===historyRange)?historyPayload:buildLocalDetail(account,historyWindow,historyRange);
  const windows=detail.windows||[];
  if(!windows.some(w=>w.id===historyWindow))historyWindow=detail.windowId||windows[0]?.id||'';
  const weeks=detail.weeks||[];
  const isAmp=account.provider==='amp';
  const values=weeks.map(w=>{const raw=isAmp?w.cost:w.peak;const num=raw==null||raw===''?NaN:Number(raw);return Number.isFinite(num)&&num>=0?num:null;});
  const maxVal=isAmp?Math.max(1,...values.filter(v=>v!=null)):100;
  const m=detail.metrics||{};
  const stride=weeks.length>=20?4:weeks.length>=10?2:1;
  const recordedWeeks=weeks.filter((w,i)=>values[i]!=null);
  const activeWeekStart=detail.burnCurve?.weekStart||historySelectedWeek||(recordedWeeks.length?recordedWeeks[recordedWeeks.length-1].start:'');

  const controls=(providerAccounts.length>1?'<label>Account <select id="history-account">'+providerAccounts.map(a=>'<option value="'+esc(a.id)+'" '+(a.id===account.id?'selected':'')+'>'+esc(reading(a).email||'Account email unavailable')+'</option>').join('')+'</select></label>':'')+(isAmp?'<span class="spacer"></span><button data-action="import-history" '+(state.historyImporting?'disabled':'')+'>'+(state.historyImporting?'Importing…':'Update AMP ('+historyRange+'W)')+'</button>':(windows.length?'<select id="history-window" aria-label="Limit">'+windows.map(w=>'<option value="'+esc(w.id)+'" '+(w.id===historyWindow?'selected':'')+'>'+esc(w.title)+'</option>').join('')+'</select>':''));

  let kpis='';
  if(isAmp){
    const wow=m.wowDelta!=null?(m.wowDelta>=0?'+':'−')+money(Math.abs(m.wowDelta)):'—';
    kpis='<div class="history-kpis">'+kpi('Period total ('+historyRange+'W)',m.totalCost!=null?money(m.totalCost):'—',(m.recordedWeeks||0)+' of '+historyRange+' weeks')+kpi('Weekly average',m.average!=null?money(m.average):'—',m.peak!=null?'Peak '+money(m.peak):'No recorded spend')+kpi('Week over week',wow,'Last full vs prior week',m.wowDelta!=null?(m.wowDelta>0?'warn':'info'):'')+kpi('Tokens & Orb hrs',m.totalTokens!=null?fmtTokens(m.totalTokens):'—',m.totalOrbHours!=null?m.totalOrbHours.toFixed(1)+'h Orb included':'—')+'</div>';
  }else{
    const wow=m.wowDelta!=null?(Math.round(m.wowDelta)>=0?'+':'−')+Math.abs(Math.round(m.wowDelta))+' pts':'—';
    const wowTone=m.wowDelta!=null?(m.wowDelta>=10?'warn':m.wowDelta<=-10?'info':''):'';
    const pressureTone=(m.highPressureWeeks||0)>=Math.max(2,Math.floor((m.recordedWeeks||0)/2))&&(m.recordedWeeks||0)>0?'warn':'';
    kpis='<div class="history-kpis">'+kpi('Week over week',wow,'Last full vs prior week',wowTone)+kpi('Period average',m.average!=null?Math.round(m.average)+'%':'—',(m.recordedWeeks||0)+' of '+historyRange+' weeks recorded')+kpi('Period peak',m.peak!=null?Math.round(m.peak)+'%':'—',(m.limitHitWeeks||0)>0?'Hit 100% in '+m.limitHitWeeks+' wk'+(m.limitHitWeeks===1?'':'s'):'Highest weekly peak')+kpi('Pressure & resets',(m.highPressureWeeks||0)+' wk ≥90%',(m.totalResets||0)+' reset drop'+(m.totalResets===1?'':'s')+' seen',pressureTone)+'</div>';
  }

  const hasAny=values.some(v=>v!=null);
  const barsHTML=weeks.map((w,i)=>{
    const v=values[i];
    const px=v==null?0:Math.round(Math.min(164,Math.max(3,(v/maxVal)*164)));
    const showAxis=i%stride===0||i===weeks.length-1;
    const isSel=!isAmp&&v!=null&&w.start===activeWeekStart;
    const valText=v==null?'':(isAmp?'$'+Math.round(v):Math.round(v)+'%');
    const tip='Week of '+shortDate(w.start)+(w.isCurrent?' (so far)':'')+': '+(v==null?'Not recorded':isAmp?money(v):Math.round(v)+'%');
    return '<button type="button" class="history-bar'+(v==null?' empty':'')+(w.isPartial?' partial':'')+(isSel?' selected':'')+'" '+(v!=null&&!isAmp?'data-action="history-week" data-value="'+esc(w.start)+'"':'disabled')+' title="'+esc(tip)+'">'+(historyRange<26&&valText?'<span class="bar-val">'+esc(valText)+'</span>':'')+'<div class="bar" style="height:'+px+'px"></div>'+(showAxis?'<small>'+esc(shortDate(w.start))+'</small>':'')+'</button>';
  }).join('');
  const chartHTML=hasAny?'<div class="history-chart-wrap"><div class="history-chart'+(historyRange>=26?' dense':'')+'">'+barsHTML+'</div></div>':'<div class="history-chart-wrap"><div class="history-chart">'+barsHTML+'</div><div class="empty">'+(isAmp?'No AMP history yet. Connect AMP and click Update AMP.':'No recorded weeks yet. Refresh usage to begin collecting history.')+'</div></div>';

  const burnHTML=!isAmp?burnCurveHTML(detail.burnCurve,p.color,recordedWeeks):'';
  const rowsTable=weeks.map((w,i)=>({w,val:values[i]})).reverse().map(({w,val})=>{
    const wkLabel=shortDate(w.start)+(w.isCurrent?' · so far':'');
    if(isAmp){
      const tok=w.tokens!=null&&Number.isFinite(Number(w.tokens))?Number(w.tokens).toLocaleString():'—';
      const orb=w.orbHours!=null&&Number.isFinite(Number(w.orbHours))?Number(w.orbHours).toFixed(1)+'h':'—';
      return '<tr><td>'+esc(wkLabel)+'</td><td>'+esc(val==null?'Not available':money(val))+'</td><td>'+esc(tok)+'</td><td>'+esc(orb)+'</td></tr>';
    }
    const sel=val!=null&&w.start===activeWeekStart;
    const cov=w.firstReading&&w.lastReading?shortDate(w.firstReading)+' – '+shortDate(w.lastReading):'—';
    return '<tr class="'+(val!=null?'selectable':'')+(sel?' is-selected':'')+'"'+(val!=null?' data-action="history-week" data-value="'+esc(w.start)+'"':'')+'><td>'+(sel?'<i class="sel-dot"></i>':'')+esc(wkLabel)+'</td><td>'+esc(val==null?'Not recorded':Math.round(val)+'%')+'</td><td>'+esc(val!=null&&w.resetDrops>0?w.resetDrops:'—')+'</td><td>'+esc(val!=null?w.count:'—')+'</td><td>'+esc(cov)+'</td></tr>';
  }).join('');
  const tableHTML='<table class="history-table"><thead><tr><th>Week</th><th>'+(isAmp?'Recorded cost (USD)':'Peak used')+'</th>'+(isAmp?'<th>Tokens</th><th>Included orb hours</th>':'<th>Resets</th><th>Readings</th><th>Observed coverage</th>')+'</tr></thead><tbody>'+rowsTable+'</tbody></table>';
  const creditsHTML=!isAmp&&(detail.latestCredits||[]).length?'<div class="history-credits"><small><strong>Latest recorded balances</strong>'+(detail.latestReadingAt?' · '+esc(date(detail.latestReadingAt)):'')+'</small>'+(detail.latestCredits||[]).map(c=>'<div class="line"><span class="muted">'+esc(c.title)+'</span><span>'+esc(c.value)+'</span></div>').join('')+'</div>':'';

  const ccHist=account.provider==='claude'&&state.claudeCode?.hasActivity?'<section class="surface history-card"><div class="history-card-head"><div><h2>Claude Code local sessions</h2><small>Read directly from ~/.claude/projects · zero network · est. API equiv.</small></div><span class="history-badge">7D LOCAL</span></div><div class="history-kpis">'+kpi('7d sessions',String(state.claudeCode.last7d.sessions),state.claudeCode.last24h.sessions+' in 24h')+kpi('7d tokens',fmtTokens(state.claudeCode.last7d.totalTokens),fmtTokens(state.claudeCode.last24h.totalTokens)+' in 24h')+kpi('Cache hit rate',state.claudeCode.last7d.cacheHitPercent!=null?Math.round(state.claudeCode.last7d.cacheHitPercent)+'%':'—',state.claudeCode.last7d.messages+' turns')+kpi('Est. API equiv.',money(state.claudeCode.last7d.estimatedApiEquivalentUsd),money(state.claudeCode.last24h.estimatedApiEquivalentUsd)+' in 24h')+'</div></section>':'';
  const cx=state.localAgents?.codex;
  const codexHist=account.provider==='codex'&&cx?.hasActivity?'<section class="surface history-card"><div class="history-card-head"><div><h2>Codex CLI local sessions</h2><small>Read directly from ~/.codex/sessions · zero network · est. API equiv.</small></div><span class="history-badge">7D LOCAL</span></div><div class="history-kpis">'+kpi('7d sessions',String(cx.last7d.sessions),cx.last24h.sessions+' in 24h')+kpi('7d tokens',fmtTokens(cx.last7d.totalTokens),fmtTokens(cx.last24h.totalTokens)+' in 24h')+kpi('Cache hit rate',cx.last7d.cacheHitPercent!=null?Math.round(cx.last7d.cacheHitPercent)+'%':'—',cx.last7d.messages+' turns')+kpi('Est. API equiv.',money(cx.last7d.estimatedApiEquivalentUsd),money(cx.last24h.estimatedApiEquivalentUsd)+' in 24h')+'</div></section>':'';
  return pageHeader('History',rangeControls)+providerTabs+(controls?'<div class="row">'+controls+'</div>':'')+'<main class="scroll history-scroll" style="--accent:'+p.color+'">'+ccHist+codexHist+kpis+'<section class="surface history-card"><div class="history-card-head"><div><h2>'+(isAmp?'AMP recorded cost':'Peak observed limit usage')+'</h2><small>'+(isAmp?'USD · current week is partial · includes covered and paid usage':'Highest quota percentage seen each calendar week · click any recorded week to inspect its burn curve')+'</small></div></div>'+chartHTML+'</section>'+burnHTML+'<section class="surface history-card">'+tableHTML+creditsHTML+'</section></main>'+footer;
}

async function syncOmarchy(){if(document.hidden||!['omarchy','omarchyProviderColors'].includes(state?.settings.theme)||!api.omarchyPalette)return;try{const colors=await api.omarchyPalette();for(const key of ['background','foreground','accent','color8','red','blue']){const value=colors[key];if(/^#[0-9a-f]{6}$/i.test(value||''))document.body.style?.setProperty?.('--omarchy-'+key,value);else document.body.style?.removeProperty?.('--omarchy-'+key);}}catch{}}
function render(){
  if(!state)return;
  const html='<div class="screen">'+(state.storageError?'<div class="notice">'+esc(state.storageError)+'</div>':'')+(page==='usage'?usage():page==='settings'?settings():historyPage())+'</div>'+contextMenuHTML();
  const sameTheme=document.body.className===state.settings.theme;
  if(html===lastRenderedHTML&&sameTheme)return;
  const scrollEl=lastRenderedPage===page?document.querySelector('.scroll'):null;
  const scrollTop=scrollEl?.scrollTop||0;
  lastRenderedPage=page;
  lastRenderedHTML=html;
  document.body.className=state.settings.theme;
  void syncOmarchy();
  document.querySelector('#app').innerHTML=html;
  if(scrollTop>0){const nextScroll=document.querySelector('.scroll');if(nextScroll)nextScroll.scrollTop=scrollTop;}
}
function contextMenuHTML(){
  if(!contextMenu)return '';
  const item=(label,action,value='',id='',checked=null,disabled=false)=>'<button role="'+(checked===null?'menuitem':'menuitemcheckbox')+'" '+(checked===null?'':'aria-checked="'+checked+'" ')+'data-action="'+action+'" data-value="'+esc(value)+'" data-id="'+esc(id)+'" '+(disabled?'disabled':'')+'><span class="context-check" aria-hidden="true">'+(checked?'<svg viewBox="0 0 16 16"><path d="m3 8 3 3 7-7" fill="none" stroke="currentColor" stroke-width="1.7"/></svg>':'')+'</span>'+esc(label)+'</button>';
  let content=item('Show Insights','ctx-insights-show','','',state.settings.showInsights!==false);
  if(contextMenu.kind==='insights')content+=item('Above providers','ctx-insights-position','top','',state.settings.insightsPlacement!=='bottom')+item('Below providers','ctx-insights-position','bottom','',state.settings.insightsPlacement==='bottom')+'<hr>'+item('Show tray badge','ctx-badge','','',state.settings.badge!==false)+item('Insights settings…','ctx-settings','insights');
  else if(contextMenu.kind==='provider'){
    const account=state.accounts.find(a=>a.id===contextMenu.id);if(!account)return '';
    const order=normalizeOrder(state.settings.order),index=order.indexOf(account.provider);
    content+='<hr>'+item('Connect account','connect','',account.id)+item('Show details for all providers','ctx-details','','',state.settings.showProviderDetails!==false)+item('Use relative dates','ctx-relative-dates','','',state.settings.relativeDates===true)+item('Provider settings…','ctx-settings','providers',account.provider)+'<hr>'+item(Number(state.settings.snoozedUntil?.[account.id]||0)>Date.now()?'Resume alerts':'Snooze alerts until reset','snooze-account','',account.id)+'<hr>'+item('Move provider up','move','-1',account.provider,null,index===0)+item('Move provider down','move','1',account.provider,null,index===order.length-1);
  }
  const label={insights:'Insights options',provider:'Provider options',dashboard:'Dashboard options'}[contextMenu.kind];
  return '<div class="context-menu" role="menu" aria-label="'+label+'" style="left:'+contextMenu.x+'px;top:'+contextMenu.y+'px">'+content+'</div>';
}
document.addEventListener('contextmenu',event=>{
  if(!state||page!=='usage'||event.target.isContentEditable||event.target.closest('input,textarea'))return;
  const insight=event.target.closest('.insights'),row=event.target.closest('.account-row');
  event.preventDefault();themeMenuOpen=false;lastFocusBeforeMenu=document.activeElement;
  contextMenu={kind:insight?'insights':row?'provider':'dashboard',id:row?.dataset.account,x:event.clientX,y:event.clientY};
  render();
  const menu=document.querySelector('.context-menu');
  if(menu){
    contextMenu.x=Math.max(8,Math.min(contextMenu.x,window.innerWidth-menu.offsetWidth-8));
    contextMenu.y=Math.max(8,Math.min(contextMenu.y,window.innerHeight-menu.offsetHeight-8));
    menu.style.left=contextMenu.x+'px';
    menu.style.top=contextMenu.y+'px';
  }
  document.querySelector('.context-menu button:not(:disabled)')?.focus?.();
});
document.addEventListener('keydown',event=>{
  if(event.key==='Escape'&&themeMenuOpen){event.preventDefault();themeMenuOpen=false;render();document.querySelector('.theme-trigger')?.focus?.();return;}
  if(contextMenu){
    if(event.key==='Escape'){event.preventDefault();contextMenu=null;render();lastFocusBeforeMenu?.focus?.();lastFocusBeforeMenu=null;return;}
    if(['ArrowDown','ArrowUp','Home','End'].includes(event.key)){
      event.preventDefault();const items=[...document.querySelectorAll('.context-menu button:not(:disabled)')];
      let index=items.indexOf(document.activeElement);
      index=event.key==='Home'?0:event.key==='End'?items.length-1:event.key==='ArrowDown'?(index+1)%items.length:(index-1+items.length)%items.length;
      items[index]?.focus();
    }
    return;
  }
  if(!state||interactiveFocusActive()||document.activeElement?.isContentEditable)return;
  if((event.metaKey||event.ctrlKey)&&event.key.toLowerCase()==='r'&&!event.altKey){
    event.preventDefault();
    if(!state.refreshing){api.refresh().then(next=>{if(next){state=next;state.ampReports=state.ampReports||[];render();if(page==='history')void ensureHistoryLoaded(true);}}).catch(e=>error(e.message));}
    return;
  }
  if(event.metaKey||event.ctrlKey||event.altKey)return;
  if(event.key==='1'){page='usage';render();}
  else if(event.key==='2'){page='history';render();void ensureHistoryLoaded();}
  else if(event.key==='3'){page='settings';render();}
  else if(event.key.toLowerCase()==='u'&&page==='usage'){void save({showUsed:!state.settings.showUsed});}
});
function interactiveFocusActive(){
  const active=document.activeElement;
  if(!active)return false;
  if(active.tagName==='SELECT'||active.tagName==='TEXTAREA')return true;
  return active.tagName==='INPUT'&&active.type!=='checkbox';
}
async function load(force=false){
  if(!force&&(document.hidden||interactiveFocusActive()||contextMenu||themeMenuOpen)){pendingRefresh=true;return;}
  const seq=++stateSeq;
  const next=await api.state();
  if(seq!==stateSeq)return;
  state=next;state.ampReports=state.ampReports||[];pendingRefresh=false;render();
  if(page==='history')void ensureHistoryLoaded();
}
async function save(value){
  const seq=++stateSeq;
  const next=await api.saveSettings(value);
  if(seq!==stateSeq)return;
  state=next;state.ampReports=state.ampReports||[];pendingRefresh=false;render();
}
function error(message){const box=document.querySelector('#error');box.hidden=false;box.textContent=message;const close=document.createElement('button');close.textContent='×';close.setAttribute('aria-label','Dismiss error');close.onclick=()=>box.hidden=true;box.append(close);}
document.addEventListener('click',async event=>{
  const button=event.target.closest('[data-action]');if(!button){if(contextMenu){contextMenu=null;render();}if(themeMenuOpen&&!event.target.closest('.theme-menu')){themeMenuOpen=false;render();}return;}const {action,id,value}=button.dataset;
  try{
    const hadMenu=Boolean(contextMenu);contextMenu=null;
    if(action!=='theme-menu'&&action!=='theme'&&themeMenuOpen)themeMenuOpen=false;
    if(action==='ctx-insights-show')await save({showInsights:state.settings.showInsights===false});
    else if(action==='ctx-insights-position')await save({insightsPlacement:value});
    else if(action==='ctx-relative-dates')await save({relativeDates:state.settings.relativeDates!==true});
    else if(action==='ctx-details')await save({showProviderDetails:state.settings.showProviderDetails===false});
    else if(action==='ctx-badge')await save({badge:state.settings.badge===false});
    else if(action==='ctx-settings'){page='settings';settingsTab=value==='accounts'?'providers':value;if(providers.some(p=>p.id===id))settingsProvider=id;addingAccount=false;render();}
    else if(action==='theme-menu'){themeMenuOpen=!themeMenuOpen;render();}
    else if(action==='theme'){themeMenuOpen=false;await save({theme:value});}
    else if(action==='page'){page=value;historyNotice='';render();if(page==='history')await ensureHistoryLoaded();}
    else if(action==='quick-add'){page='settings';settingsTab='providers';addingAccount=true;render();}
    else if(action==='connect-accounts'){page='settings';settingsTab='providers';render();}
    else if(action==='settings-tab'){settingsTab=value==='accounts'?'providers':value;render();}
    else if(action==='settings-provider'){settingsProvider=id;render();}
    else if(action==='toggle-add-account'){addingAccount=!addingAccount;render();}
    else if(action==='clear-plan')await save({plans:{...state.settings.plans,[id]:''}});
    else if(action==='history-tab'){historyTab=value;historySelectedWeek='';historyNotice='';render();await ensureHistoryLoaded();}
    else if(action==='history-range'){historyRange=Number(value)||12;historySelectedWeek='';render();await ensureHistoryLoaded(true);}
    else if(action==='history-drill'){historyTab=value;historyAccount=id;historyWindow='';historySelectedWeek='';historyNotice='';render();await ensureHistoryLoaded(true);}
    else if(action==='history-week'){if(value){historySelectedWeek=value;render();await ensureHistoryLoaded(true);}}
    else if(action==='export-history'){const saved=await api.exportHistory(value,historyTab==='all'?null:historyAccount,historyTab==='all'||historyTab==='amp'?null:historyWindow,historyRange);if(saved){historyNotice='Exported '+saved;render();}}
    else if(action==='import-history-file'){const res=await api.importHistoryFile?.();if(res?.summaryText){historyNotice=res.summaryText;await load(true);await ensureHistoryLoaded(true);}}
    else if(action==='copy-digest'){const md=await api.weeklyDigest?.(historyRange);if(md&&navigator.clipboard?.writeText){await navigator.clipboard.writeText(md);historyNotice='Copied '+historyRange+'-week Markdown digest to clipboard.';render();}}
    else if(action==='export-ics'){const saved=await api.exportCalendarICS?.();if(saved){historyNotice='Exported '+saved;render();}}
    else if(action==='choose-sync-folder'){const next=await api.chooseSyncFolder?.();if(next){state=next;state.ampReports=state.ampReports||[];render();}}
    else if(action==='sync-folder-now'){const next=await api.syncHistoryFolder?.();if(next){state=next;state.ampReports=state.ampReports||[];render();}}
    else if(action==='clear-sync-folder'){const next=await api.clearSyncFolder?.();if(next){state=next;state.ampReports=state.ampReports||[];render();}}
    else if(action==='snooze-account'){const isSnoozed=Number(state.settings.snoozedUntil?.[id]||0)>Date.now();const r=state.readings.find(x=>x.id===id);const nextReset=(r?.windows||[]).map(w=>Date.parse(w.resetsAt)).filter(t=>Number.isFinite(t)&&t>Date.now()).sort((a,b)=>a-b)[0]||(Date.now()+6*3600000);const next=await api.snoozeAccount?.(id,isSnoozed?null:nextReset);if(next){state=next;state.ampReports=state.ampReports||[];render();}}
    else if(action==='toggle-pin'){const next=await api.setAlwaysOnTop?.(!state.pinned);if(next){state=next;state.ampReports=state.ampReports||[];render();}}
    else if(action==='save-openrouter'){const inp=document.querySelector('#openrouter-key');const key=inp?.value?.trim()||'';if(inp)inp.value='';if(!key)throw Error('Enter an OpenRouter API key.');const next=await api.saveOpenRouterKey?.(key);if(next){state=next;state.ampReports=state.ampReports||[];render();}}
    else if(action==='remove-openrouter'){const next=await api.removeOpenRouterKey?.();if(next){state=next;state.ampReports=state.ampReports||[];render();}}
    else if(action==='reveal-history'){await api.revealHistory();}
    else if(action==='check-updates'){updateChecking=true;render();try{updateStatus=await api.checkUpdates();}finally{updateChecking=false;render();}}
    else if(action==='open-release'){await api.openRelease();}
    else if(action==='provider'){
      if(page==='history'){historyTab=id;historyAccount=accounts().find(a=>a.provider===id)?.id||'';historyWindow='';historySelectedWeek='';historyNotice='';render();await ensureHistoryLoaded(true);}
      else{selectedProvider=id;render();}
    }
    else if(action==='layout')await save({layout:value});
    else if(action==='toggle-usage')await save({showUsed:!state.settings.showUsed});
    else if(action==='refresh'){const seq=++stateSeq;const next=await api.refresh();if(next&&seq===stateSeq){state=next;state.ampReports=state.ampReports||[];render();if(page==='history')void ensureHistoryLoaded(true);}else await load(true);}
    else if(action==='connect'){if(hadMenu)render();await api.connect(id);}
    else if(action==='open'){if(hadMenu)render();await api.openUsage(id);}
    else if(action==='quit')await api.quit();
    else if(action==='choose-cli'){await api.chooseCLI(id);await load(true);}
    else if(action==='move'){const order=normalizeOrder(state.settings.order),i=order.indexOf(id),j=i+Number(value);if(j>=0&&j<order.length){[order[i],order[j]]=[order[j],order[i]];await save({order});}else if(hadMenu)render();}
    else if(action==='add'){
      const provider=document.querySelector('#new-provider').value,email=document.querySelector('#new-email').value;
      const field=provider==='amp'?document.querySelector('#new-token'):null;
      const token=field?.value||'';
      if(field)field.value='';
      button.disabled=true;
      try{
        const seq=++stateSeq;
        const next=await api.addAccount({provider,email,token});
        addingAccount=false;
        if(next&&seq===stateSeq){state=next;state.ampReports=state.ampReports||[];render();}else await load(true);
      }catch(err){
        if(field){const hint=document.querySelector('#new-account-hint');if(hint)hint.hidden=false;}
        else button.disabled=false;
        throw err;
      }
    }
    else if(action==='import-history'){await api.importHistory(historyAccount,historyRange);await load(true);await ensureHistoryLoaded(true);}
    else if(hadMenu)render();
  }catch(e){error(e.message||String(e));}
});
document.addEventListener('input',event=>{
  if(!['new-email','new-token'].includes(event.target.id))return;
  const email=document.querySelector('#new-email')?.value.trim(),token=document.querySelector('#new-token');
  const ready=Boolean(email)&&(!token||Boolean(token.value.trim()));
  const button=document.querySelector('[data-action="add"]');if(button)button.disabled=!ready;
  const hint=document.querySelector('#new-account-hint');if(hint)hint.hidden=ready;
});
document.addEventListener('change',async event=>{
  const input=event.target;try{
    if(input.id==='insightsPlacement'||input.id==='displayCurrency')await save({[input.id]:input.value});
    else if(input.id==='monthlyBudgetUsd'){const raw=input.value.trim();const val=raw===''||Number(raw)<=0?null:Number(raw);if(val!==null&&(!Number.isFinite(val)||val>100000))throw Error('Enter a monthly budget between 0 and 100000.');await save({monthlyBudgetUsd:val});}
    else if(input.id==='launchAtLogin'){const seq=++stateSeq;const next=await api.setLaunchAtLogin(input.checked);if(next&&seq===stateSeq){state=next;state.ampReports=state.ampReports||[];render();}else await load(true);}
    else if(['showUsed','badge','showInsights','showProviderDetails','relativeDates','alertsEnabled','alertsNotifyOnReset','alertsNotifyOnExpiring','alertsQuietEnabled'].includes(input.id))await save({[input.id]:input.checked});
    else if(['interval','ahead','behind','minimumElapsed','alertsWarnThreshold','alertsQuietStart','alertsQuietEnd'].includes(input.id))await save({[input.id]:Number(input.value)});
    else if(input.dataset.renewal){const day=Number(input.value);if(input.value!==''&&(!Number.isInteger(day)||day<1||day>31))throw Error('Choose a billing day from 1 to 31.');await save({renewalDates:{...state.settings.renewalDates,[input.dataset.renewal]:input.value===''?'':'2000-01-'+String(day).padStart(2,'0')}});}
    else if(input.dataset.plan)await save({plans:{...state.settings.plans,[input.dataset.plan]:input.value}});
    else if(input.dataset.monthlyCost){const raw=input.value.trim();const val=raw===''?null:Number(raw);if(val!==null&&(!Number.isFinite(val)||val<0||val>100000))throw Error('Enter a monthly cost between 0 and 100000.');await save({monthlyCosts:{...(state.settings.monthlyCosts||{}),[input.dataset.monthlyCost]:val}});}
    else if(input.id==='history-account'){historyAccount=input.value;historyWindow='';historySelectedWeek='';render();await ensureHistoryLoaded(true);}
    else if(input.id==='history-window'){historyWindow=input.value;historySelectedWeek='';render();await ensureHistoryLoaded(true);}
  }catch(e){error(e.message);}
});
document.addEventListener('dragstart',event=>{const row=event.target.closest('.account-row');if(row)event.dataTransfer.setData('text/plain',row.dataset.provider);});
document.addEventListener('dragover',event=>{if(event.target.closest('.account-row'))event.preventDefault();});
document.addEventListener('drop',async event=>{const row=event.target.closest('.account-row');if(!row)return;event.preventDefault();const source=event.dataTransfer.getData('text/plain'),target=row.dataset.provider,order=normalizeOrder(state.settings.order),i=order.indexOf(source),j=order.indexOf(target);if(i<0||i===j)return;order.splice(i,1);order.splice(j,0,source);try{await save({order});}catch(e){error(e.message);}});
document.addEventListener('visibilitychange',()=>{if(!document.hidden){if(pendingRefresh)load().catch(()=>{});void syncOmarchy();}});
api.onUpdate(()=>load().catch(e=>error(e.message)));
load(true).catch(e=>error(e.message));

function tickStatusAge(){
  if(document.hidden||page!=='usage'||!state||state.refreshing)return;
  const el=document.querySelector?.('.update-status');
  if(!el)return;
  const times=(state.readings||[]).map(r=>Date.parse(r.fetchedAt)).filter(Number.isFinite);
  if(!times.length)return;
  const age=Math.max(0,Math.round((Date.now()-Math.max(...times))/1000));
  const alerts=insights(state.readings,state.settings);
  el.textContent='Updated '+(age<60?age+'s':Math.floor(age/60)+'m')+' ago'+(alerts.length?' · '+alerts.length+' insights':'');
}
setInterval(()=>{if(!document.hidden){void syncOmarchy();tickStatusAge();}},5000);
