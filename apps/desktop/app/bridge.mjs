const tauri=window.__TAURI__;
if(!tauri?.core?.invoke) throw Error('Desktop bridge unavailable.');
const {invoke}=tauri.core;
window.aiBar={
  omarchyPalette:()=>invoke('omarchy_palette'),
  state:()=>invoke('state'),
  refresh:()=>invoke('refresh'),
  saveSettings:value=>invoke('settings',{value}),
  connect:id=>invoke('connect',{id}),
  addAccount:value=>invoke('add_account',{value}),
  openUsage:id=>invoke('open_usage',{id}),
  chooseCLI:id=>invoke('choose_cli',{id}),
  importHistory:(id,weeks)=>invoke('history_import',weeks==null?{id}:{id,weeks}),
  historyOverview:weeks=>invoke('history_overview',{weeks}),
  historyDetail:(accountId,windowId,weeks,selectedWeek)=>invoke('history_detail',{accountId,windowId:windowId||null,weeks,selectedWeek:selectedWeek||null}),
  exportHistory:(format,accountId,windowId,weeks)=>invoke('export_history',{format,accountId:accountId||null,windowId:windowId||null,weeks}),
  importHistoryFile:()=>invoke('import_history_file'),
  revealHistory:()=>invoke('reveal_history'),
  setLaunchAtLogin:enabled=>invoke('set_launch_at_login',{enabled}),
  saveOpenRouterKey:key=>invoke('save_openrouter_key',{key}),
  removeOpenRouterKey:()=>invoke('remove_openrouter_key'),
  setAlwaysOnTop:pinned=>invoke('set_always_on_top',{pinned}),
  weeklyDigest:weeks=>invoke('weekly_digest',{weeks}),
  exportCalendarICS:()=>invoke('export_calendar_ics'),
  chooseSyncFolder:()=>invoke('choose_sync_folder'),
  syncHistoryFolder:()=>invoke('sync_history_folder'),
  clearSyncFolder:()=>invoke('clear_sync_folder'),
  snoozeAccount:(id,untilMs)=>invoke('snooze_account',{id,untilMs:untilMs??null}),
  checkUpdates:()=>invoke('check_updates'),
  openRelease:()=>invoke('open_release'),
  quit:()=>invoke('quit'),
  onUpdate:callback=>{const subscription=tauri.event.listen('update',callback);return()=>subscription.then(unlisten=>unlisten()).catch(()=>{});}
};
