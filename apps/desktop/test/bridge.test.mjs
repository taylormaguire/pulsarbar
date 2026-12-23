import test from 'node:test';
import assert from 'node:assert/strict';
test('Tauri bridge preserves command arguments and unsubscribes updates',async()=>{
 const calls=[];let unsubscribed=false;
 globalThis.window={__TAURI__:{core:{invoke:async(command,args)=>{calls.push({command,args});return {ok:true};}},event:{listen:async(event,callback)=>{assert.equal(event,'update');callback();return()=>{unsubscribed=true;};}}}};
 await import('../app/bridge.mjs');const api=window.aiBar;
 await api.state();await api.refresh();await api.saveSettings({theme:'flat'});await api.connect('claude');await api.addAccount({provider:'amp',email:'test@example.invalid'});await api.openUsage('amp');await api.chooseCLI('codex');await api.importHistory('amp');await api.historyOverview(12);await api.historyDetail('claude','weekly',12,null);await api.exportHistory('csv','claude','weekly',12);await api.revealHistory();await api.setLaunchAtLogin(true);await api.checkUpdates();await api.openRelease();await api.quit();
 assert.deepEqual(calls,[{command:'state',args:undefined},{command:'refresh',args:undefined},{command:'settings',args:{value:{theme:'flat'}}},{command:'connect',args:{id:'claude'}},{command:'add_account',args:{value:{provider:'amp',email:'test@example.invalid'}}},{command:'open_usage',args:{id:'amp'}},{command:'choose_cli',args:{id:'codex'}},{command:'history_import',args:{id:'amp'}},{command:'history_overview',args:{weeks:12}},{command:'history_detail',args:{accountId:'claude',windowId:'weekly',weeks:12,selectedWeek:null}},{command:'export_history',args:{format:'csv',accountId:'claude',windowId:'weekly',weeks:12}},{command:'reveal_history',args:undefined},{command:'set_launch_at_login',args:{enabled:true}},{command:'check_updates',args:undefined},{command:'open_release',args:undefined},{command:'quit',args:undefined}]);
 let updated=false;const stop=api.onUpdate(()=>{updated=true;});stop();await Promise.resolve();await Promise.resolve();assert.ok(updated);assert.ok(unsubscribed);
 delete globalThis.window;
});
