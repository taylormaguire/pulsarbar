use crate::{
    model::{self, Account, Data},
    process::{self, Rpc},
    providers,
};
use chrono::{SecondsFormat, Utc};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    ops::Deref,
    path::PathBuf,
    sync::{
        atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering},
        Arc, LazyLock,
    },
    time::{Duration, SystemTime},
};
use tauri::{
    webview::PageLoadEvent, AppHandle, Emitter, Manager, WebviewUrl, WebviewWindow,
    WebviewWindowBuilder,
};
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_opener::OpenerExt;
use tokio::sync::Mutex;

static EMAIL_RE: LazyLock<regex::Regex> =
    LazyLock::new(|| regex::Regex::new(r"^[^\s@]+@[^\s@]+\.[^\s@]+$").unwrap());

struct ZeroizingString(String);
impl Drop for ZeroizingString {
    fn drop(&mut self) {
        // SAFETY: zeroing the String's own initialized UTF-8 bytes before deallocation.
        unsafe {
            let bytes = self.0.as_bytes_mut();
            for b in bytes.iter_mut() {
                std::ptr::write_volatile(b, 0);
            }
            std::sync::atomic::compiler_fence(Ordering::SeqCst);
        }
    }
}

struct ZeroizingEnv(HashMap<String, String>);
impl Deref for ZeroizingEnv {
    type Target = HashMap<String, String>;
    fn deref(&self) -> &Self::Target {
        &self.0
    }
}
impl Drop for ZeroizingEnv {
    fn drop(&mut self) {
        for v in self.0.values_mut() {
            // SAFETY: zeroing each secret value's initialized UTF-8 bytes before deallocation.
            unsafe {
                for b in v.as_bytes_mut().iter_mut() {
                    std::ptr::write_volatile(b, 0);
                }
            }
        }
        std::sync::atomic::compiler_fence(Ordering::SeqCst);
    }
}

struct AtomicResetGuard<'a>(&'a AtomicBool);
impl Drop for AtomicResetGuard<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

pub struct Backend {
    pub data: Mutex<Data>,
    pub clients: Mutex<HashMap<String, Arc<Mutex<Rpc>>>>,
    pub refreshing: AtomicBool,
    pub importing: AtomicBool,
    pub dialog_open: AtomicBool,
    pub pinned: AtomicBool,
    launch_at_login: AtomicBool,
    history_flush_scheduled: AtomicBool,
    last_tray_count: AtomicUsize,
    last_tray_tooltip: Mutex<String>,
    last_fast_snapshot: Mutex<String>,
    billing_refreshes: Mutex<HashMap<String, std::time::Instant>>,
    poll_generations: Mutex<HashMap<String, u64>>,
    verified_release_url: Mutex<Option<String>>,
    claude_code: Mutex<Option<Value>>,
    local_agents: Mutex<Option<Value>>,
    sync_status: Mutex<Option<String>>,
    last_folder_sync: Mutex<Option<std::time::Instant>>,
    sync_seen_peers: Mutex<HashMap<String, (SystemTime, u64)>>,
    last_synced_revision: AtomicU64,
    openrouter: Mutex<Option<Value>>,
    openrouter_error: Mutex<Option<String>>,
    openrouter_configured: AtomicBool,
    alert_evaluator: Mutex<model::AlertEvaluator>,
}
impl Backend {
    pub fn new(root: PathBuf) -> Self {
        let or_configured = keyring::Entry::new("com.taylor.aibar.openrouter", "default")
            .and_then(|e| e.get_password())
            .map(ZeroizingString)
            .is_ok();
        let login_enabled = launch_at_login_enabled();
        Self {
            data: Mutex::new(Data::load(root)),
            clients: Mutex::new(HashMap::new()),
            refreshing: AtomicBool::new(false),
            importing: AtomicBool::new(false),
            dialog_open: AtomicBool::new(false),
            pinned: AtomicBool::new(false),
            launch_at_login: AtomicBool::new(login_enabled),
            history_flush_scheduled: AtomicBool::new(false),
            last_tray_count: AtomicUsize::new(usize::MAX),
            last_tray_tooltip: Mutex::new(String::new()),
            last_fast_snapshot: Mutex::new(String::new()),
            billing_refreshes: Mutex::new(HashMap::new()),
            poll_generations: Mutex::new(HashMap::new()),
            verified_release_url: Mutex::new(None),
            claude_code: Mutex::new(None),
            local_agents: Mutex::new(None),
            sync_status: Mutex::new(None),
            last_folder_sync: Mutex::new(None),
            sync_seen_peers: Mutex::new(HashMap::new()),
            last_synced_revision: AtomicU64::new(0),
            openrouter: Mutex::new(None),
            openrouter_error: Mutex::new(None),
            openrouter_configured: AtomicBool::new(or_configured),
            alert_evaluator: Mutex::new(model::AlertEvaluator::default()),
        }
    }
    pub fn schedule_history_flush(self: &Arc<Self>) {
        if self.history_flush_scheduled.swap(true, Ordering::SeqCst) {
            return;
        }
        let backend = self.clone();
        tauri::async_runtime::spawn(async move {
            tokio::time::sleep(Duration::from_millis(1200)).await;
            backend
                .history_flush_scheduled
                .store(false, Ordering::SeqCst);
            let _ = backend.flush_history().await;
        });
    }
    pub async fn flush_history(&self) -> Result<(), String> {
        let payload = {
            let mut data = self.data.lock().await;
            if !data.history_dirty {
                return Ok(());
            }
            data.history_dirty = false;
            data.history_payload()
        };
        let (path, value) = match payload {
            Ok(pair) => pair,
            Err(error) => {
                self.data.lock().await.error = Some(error.clone());
                return Err(error);
            }
        };
        let write_result = tauri::async_runtime::spawn_blocking(move || model::atomic(&path, &value))
            .await
            .map_err(|_| "Could not save usage history.".to_string())
            .and_then(|r| r);
        if let Err(error) = write_result {
            let mut data = self.data.lock().await;
            data.history_dirty = true;
            data.error = Some(error.clone());
            return Err(error);
        }
        Ok(())
    }
    async fn next_poll_generation(&self, label: &str) -> u64 {
        let mut gens = self.poll_generations.lock().await;
        let next = gens.get(label).copied().unwrap_or(0).wrapping_add(1);
        gens.insert(label.to_string(), next);
        next
    }
    async fn is_current_poll_generation(&self, label: &str, gen_id: u64) -> bool {
        self.poll_generations.lock().await.get(label).copied() == Some(gen_id)
    }
    pub async fn snapshot(&self) -> Value {
        let d = self.data.lock().await;
        let accounts = d
            .saved
            .accounts
            .iter()
            .map(|a| {
                json!({
                    "id": a.id, "provider": a.provider, "primary": a.primary, "email": a.email
                })
            })
            .collect::<Vec<_>>();
        let now = Utc::now();
        let claude_code = self.claude_code.lock().await.clone();
        let local_agents = self.local_agents.lock().await.clone();
        let sync_status = self.sync_status.lock().await.clone();
        let openrouter = self.openrouter.lock().await.clone();
        let openrouter_error = self.openrouter_error.lock().await.clone();
        let best = model::best_headroom(&d.readings, now);
        let upcoming = model::upcoming_events(&d, now, 8);
        json!({
            "accounts": accounts,
            "settings": d.saved.settings,
            "readings": d.readings,
            "recordedAccounts": d.recorded_accounts(),
            "historyMeta": d.history_meta(),
            "claudeCode": claude_code,
            "localAgents": local_agents,
            "bestHeadroom": best,
            "upcomingEvents": upcoming,
            "syncFolderStatus": sync_status,
            "openRouter": openrouter,
            "openRouterError": openrouter_error,
            "openRouterConfigured": self.openrouter_configured.load(Ordering::Relaxed),
            "pinned": self.pinned.load(Ordering::Relaxed),
            "launchAtLogin": self.launch_at_login.load(Ordering::Relaxed),
            "refreshing": self.refreshing.load(Ordering::Relaxed),
            "historyImporting": self.importing.load(Ordering::Relaxed),
            "storageError": d.error,
            "platform": std::env::consts::OS,
            "version": env!("CARGO_PKG_VERSION")
        })
    }
    async fn account(&self, id: &str) -> Result<Account, String> {
        self.data
            .lock()
            .await
            .saved
            .accounts
            .iter()
            .find(|a| a.id == id)
            .cloned()
            .ok_or("Account not found.".into())
    }
    async fn executable(&self, a: &Account) -> Result<PathBuf, String> {
        let d = self.data.lock().await;
        process::executable(
            if a.provider == "gemini" {
                "agy"
            } else {
                &a.provider
            },
            d.saved.settings["commands"][&a.provider].as_str(),
        )
    }
    async fn profile(&self, a: &Account) -> Result<PathBuf, String> {
        self.data.lock().await.profile(a)
    }
    async fn web_profile(&self, a: &Account) -> Result<PathBuf, String> {
        let path = self.profile(a).await?.join("webview");
        model::private_directory(&path)?;
        Ok(path)
    }
    async fn env(&self, a: &Account) -> Result<ZeroizingEnv, String> {
        let mut env = HashMap::new();
        if a.provider == "amp" && !a.primary {
            let id = a.id.clone();
            let raw_token = tauri::async_runtime::spawn_blocking(move || {
                keyring::Entry::new("com.taylor.aibar.desktop", &id)
                    .and_then(|entry| entry.get_password())
                    .map(ZeroizingString)
            })
            .await
            .map_err(|_| "Credential store unavailable.")?
            .map_err(|_| "Unlock the system credential store or reconnect this AMP account.")?;
            let token = raw_token.0.trim().to_string();
            drop(raw_token);
            if token.is_empty() || token.len() > 8192 || token.chars().any(char::is_control) {
                let _ = ZeroizingString(token);
                return Err("Saved AMP token is invalid. Reconnect this AMP account.".into());
            }
            env.insert("AMP_API_KEY".into(), token);
        }
        if a.provider == "gemini" && !a.primary {
            env.insert(
                "ANTIGRAVITY_GEMINI_DIR".into(),
                self.profile(a).await?.to_string_lossy().into(),
            );
            env.insert("AGY_CLI_FORCE_FILE_TOKEN_STORAGE".into(), "1".into());
        }
        Ok(ZeroizingEnv(env))
    }
    async fn client(&self, a: &Account) -> Result<Arc<Mutex<Rpc>>, String> {
        let existing = self.clients.lock().await.get(&a.id).cloned();
        if let Some(client) = existing {
            if client.lock().await.live() {
                return Ok(client);
            }
        }
        let file = self.executable(a).await?;
        let profile = if a.primary {
            None
        } else {
            Some(self.profile(a).await?)
        };
        let started = Arc::new(Mutex::new(Rpc::start(&file, profile.as_deref()).await?));
        let mut map = self.clients.lock().await;
        if let Some(current) = map.get(&a.id).cloned() {
            drop(map);
            if current.lock().await.live() {
                started.lock().await.stop().await;
                return Ok(current);
            }
            let mut map = self.clients.lock().await;
            map.insert(a.id.clone(), started.clone());
            return Ok(started);
        }
        map.insert(a.id.clone(), started.clone());
        Ok(started)
    }
    pub async fn refresh_account(self: &Arc<Self>, app: &AppHandle, account: Account) -> Result<(), String> {
        if account.provider == "claude" || account.provider == "grok" {
            if let Err(error) = open_claude(app, &account, false).await {
                self.data.lock().await.set_reading(&account, Err(error.clone()));
                notify(app, self).await;
                return Err(error);
            }
            return Ok(());
        }
        let result: Result<Value, String> = async {
            let now = Utc::now();
            match account.provider.as_str() {
                "codex" => {
                    let client = self.client(&account).await?;
                    let mut client = client.lock().await;
                    let raw = client.call("account/rateLimits/read", json!({})).await?;
                    let mut reading = providers::codex(&raw, now)?;
                    if let Ok(value) = client
                        .call("account/read", json!({"refreshToken":false}))
                        .await
                    {
                        reading["email"] = json!(value["account"]["email"].as_str());
                    }
                    Ok(reading)
                }
                "amp" => providers::amp(
                    &process::run(
                        &self.executable(&account).await?,
                        &["usage".into(), "--no-color".into()],
                        &self.env(&account).await?.0,
                    )
                    .await?,
                    now,
                ),
                "gemini" => {
                    let text = process::run(
                        &self.executable(&account).await?,
                        &["usage".into(), "--json".into()],
                        &self.env(&account).await?.0,
                    )
                    .await?;
                    let raw: Value = serde_json::from_str(&text)
                        .map_err(|_| "Antigravity returned invalid JSON")?;
                    let mut reading = providers::gemini(&raw, now)?;
                    let profile = if account.primary {
                        dirs::home_dir()
                            .ok_or("Home directory unavailable")?
                            .join(".gemini")
                    } else {
                        self.profile(&account).await?
                    };
                    if let Some(value) =
                        model::read_file(&profile.join("google_accounts.json"), 1024 * 1024)
                            .ok()
                            .and_then(|b| serde_json::from_slice::<Value>(&b).ok())
                    {
                        reading["email"] = json!(value["active"].as_str());
                    }
                    Ok(reading)
                }
                _ => Err("Unknown provider.".into()),
            }
        }
        .await;
        let (outcome, dirty) = {
            let mut data = self.data.lock().await;
            data.set_reading(&account, result);
            let outcome = data
                .readings
                .iter()
                .find(|r| r["id"] == account.id)
                .and_then(|r| r["error"].as_str())
                .map(str::to_string);
            (outcome, data.history_dirty)
        };
        if dirty {
            self.schedule_history_flush();
        }
        notify(app, self).await;
        match outcome {
            Some(error) => Err(error),
            None => Ok(()),
        }
    }
    pub async fn refresh(self: &Arc<Self>, app: AppHandle) {
        if self.refreshing.swap(true, Ordering::SeqCst) {
            return;
        }
        let _guard = AtomicResetGuard(&self.refreshing);
        notify(&app, self).await;
        let accounts = self.data.lock().await.saved.accounts.clone();
        let mut tasks = tokio::task::JoinSet::new();
        for account in accounts {
            let backend = self.clone();
            let app = app.clone();
            tasks.spawn(async move {
                let _ = backend.refresh_account(&app, account).await;
            });
        }
        {
            let backend = self.clone();
            tasks.spawn(async move {
                backend.refresh_claude_code().await;
            });
        }
        {
            let backend = self.clone();
            tasks.spawn(async move {
                backend.refresh_openrouter().await;
            });
        }
        while tasks.join_next().await.is_some() {}
        self.sync_folder_if_due(false).await;
        drop(_guard);
        notify(&app, self).await;
    }

    pub async fn refresh_claude_code(&self) {
        if let Ok(summary) = tauri::async_runtime::spawn_blocking(|| {
            pulsarbar_providers::codex_local::LocalAgentSummary::scan_default(Utc::now())
        })
        .await
        {
            *self.claude_code.lock().await = summary.claude_code.as_ref().map(|c| c.to_json());
            *self.local_agents.lock().await = Some(summary.to_json());
        }
    }

    pub async fn sync_folder_if_due(&self, force: bool) {
        let folder = {
            let d = self.data.lock().await;
            d.saved.settings["syncFolder"]
                .as_str()
                .unwrap_or("")
                .trim()
                .to_string()
        };
        if folder.is_empty() {
            return;
        }
        if !force {
            let last = self.last_folder_sync.lock().await;
            if last.is_some_and(|t| t.elapsed() < Duration::from_secs(600)) {
                return;
            }
        }
        *self.last_folder_sync.lock().await = Some(std::time::Instant::now());
        let host = model::safe_host_slug();
        let path = PathBuf::from(&folder);
        let mut seen = if force {
            HashMap::new()
        } else {
            self.sync_seen_peers.lock().await.clone()
        };

        // 1) Read changed peer files OFF the data Mutex.
        let read_path = path.clone();
        let read_host = host.clone();
        let read_res = tauri::async_runtime::spawn_blocking(move || {
            let r = model::read_sync_folder_peers(&read_path, &read_host, &mut seen);
            (r, seen)
        })
        .await;
        let (peer_blobs, total_peers) = match read_res {
            Ok((Ok((blobs, peers)), updated_seen)) => {
                *self.sync_seen_peers.lock().await = updated_seen;
                (blobs, peers)
            }
            Ok((Err(err), _)) => {
                *self.sync_status.lock().await = Some(format!("Sync failed: {err}"));
                return;
            }
            Err(_) => {
                *self.sync_status.lock().await = Some("Sync failed.".into());
                return;
            }
        };

        // 2) Merge peer blobs briefly under data lock & snapshot export JSON only if needed.
        let mut merged_peers = 0usize;
        let mut added_samples = 0usize;
        let mut added_amp = 0usize;
        let (export_val, current_rev, need_write) = {
            let mut d = self.data.lock().await;
            for buf in peer_blobs {
                if let Ok(summary) = d.import_history_bytes(&buf) {
                    merged_peers += 1;
                    added_samples += summary["addedSamples"].as_u64().unwrap_or(0) as usize;
                    added_amp += summary["addedAmpReports"].as_u64().unwrap_or(0) as usize;
                }
            }
            let rev = d.history_revision;
            let changed = force
                || added_samples > 0
                || added_amp > 0
                || rev != self.last_synced_revision.load(Ordering::Relaxed);
            let export = if changed {
                Some(d.export_history_json(26))
            } else {
                None
            };
            (export, rev, changed)
        };

        // 3) Encode and write own sync file OFF the data Mutex.
        let own_name = if need_write {
            let Some(val) = export_val else { return };
            let write_path = path.clone();
            let write_host = host.clone();
            let write_res = tauri::async_runtime::spawn_blocking(move || -> Result<String, String> {
                let bytes = serde_json::to_vec(&val)
                    .map_err(|_| "Could not encode sync snapshot.".to_string())?;
                model::write_sync_snapshot(&write_path, &write_host, &bytes)
            })
            .await;
            match write_res {
                Ok(Ok(name)) => {
                    self.last_synced_revision.store(current_rev, Ordering::Relaxed);
                    name
                }
                Ok(Err(err)) => {
                    *self.sync_status.lock().await = Some(format!("Sync failed: {err}"));
                    return;
                }
                Err(_) => {
                    *self.sync_status.lock().await = Some("Sync failed.".into());
                    return;
                }
            }
        } else {
            model::own_sync_filename(&host)
        };

        let summary_text = if total_peers == 0 {
            format!("Synced local snapshot to {own_name} (no peer machines yet).")
        } else if merged_peers == 0 {
            format!("Synced {own_name} · {total_peers} peer(s) already up to date.")
        } else {
            format!(
                "Synced {own_name} · {total_peers} peer(s): merged {added_samples} snapshots, {added_amp} AMP weeks."
            )
        };
        *self.sync_status.lock().await = Some(summary_text);
        let _ = self.flush_history().await;
    }

    pub async fn refresh_openrouter(&self) {
        if !self.openrouter_configured.load(Ordering::Relaxed) {
            return;
        }
        let key_res = tauri::async_runtime::spawn_blocking(|| {
            keyring::Entry::new("com.taylor.aibar.openrouter", "default")
                .and_then(|e| e.get_password())
                .map(ZeroizingString)
        })
        .await;
        let Ok(Ok(key)) = key_res else {
            return;
        };
        match pulsarbar_providers::openrouter::fetch_openrouter_credits(&key.0).await {
            Ok(snap) => {
                *self.openrouter.lock().await = Some(snap);
                *self.openrouter_error.lock().await = None;
            }
            Err(err) => {
                *self.openrouter_error.lock().await = Some(err);
            }
        }
    }
    pub async fn connect(self: &Arc<Self>, app: &AppHandle, id: &str) -> Result<(), String> {
        let account = self.account(id).await?;
        let provider = account.provider.clone();
        match provider.as_str() {
            "claude" | "grok" => open_claude(app, &account, true).await?,
            "codex" => {
                let client = self.client(&account).await?;
                let result = client
                    .lock()
                    .await
                    .call("account/login/start", json!({"type":"chatgpt"}))
                    .await?;
                let url = result["authUrl"]
                    .as_str()
                    .ok_or("Codex returned no login address")?;
                if !auth_url_allowed(url) {
                    return Err("Codex returned an unexpected login address.".into());
                }
                app.opener()
                    .open_url(url, None::<String>)
                    .map_err(|_| "Could not open Codex sign-in")?;
                let app = app.clone();
                let backend = self.clone();
                let poll_account = account.clone();
                tauri::async_runtime::spawn(async move {
                    for _ in 0..60 {
                        tokio::time::sleep(Duration::from_secs(2)).await;
                        let _ = backend.refresh_account(&app, poll_account.clone()).await;
                        if backend.data.lock().await.readings.iter().any(|r| {
                            r["id"] == poll_account.id
                                && r["error"].is_null()
                                && r["fetchedAt"].is_string()
                        }) {
                            break;
                        }
                    }
                });
            }
            "amp" => {
                if account.primary {
                    app.opener()
                        .open_url("https://ampcode.com/settings", None::<String>)
                        .map_err(|_| "Could not open AMP settings")?;
                } else {
                    self.refresh_account(app, account).await?;
                }
            }
            "gemini" => self.gemini_login(&account).await?,
            _ => return Err("Unknown provider.".into()),
        }
        {
            let mut data = self.data.lock().await;
            let mut active = data.saved.settings["activeProviders"]
                .as_array()
                .cloned()
                .unwrap_or_default();
            if !active.iter().any(|p| p == &provider) {
                active.push(json!(provider));
                data.update_settings(json!({"activeProviders": active}))?;
            }
        }
        notify(app, self).await;
        Ok(())
    }
    async fn gemini_login(&self, account: &Account) -> Result<(), String> {
        let file = self.executable(account).await?;
        let env = self.env(account).await?;
        let home = dirs::home_dir().ok_or("Home directory unavailable")?;
        #[cfg(windows)]
        {
            use std::os::windows::process::CommandExt;
            process::windows_command(&file, &[])?
                .current_dir(home)
                .env_clear()
                .envs(process::child_environment())
                .envs(env.iter())
                .creation_flags(0x00000010)
                .spawn()
                .map_err(|_| "Open a terminal and run agy to sign in.")?;
        }
        #[cfg(not(windows))]
        {
            let terminals = if std::env::var("XDG_CURRENT_DESKTOP")
                .unwrap_or_default()
                .to_lowercase()
                .contains("hyprland")
            {
                vec!["alacritty", "kitty", "foot", "x-terminal-emulator"]
            } else {
                vec![
                    "x-terminal-emulator",
                    "gnome-terminal",
                    "konsole",
                    "kitty",
                    "alacritty",
                    "foot",
                ]
            };
            let mut opened = false;
            for terminal in terminals {
                if let Ok(binary) = process::executable(terminal, None) {
                    let arg = if terminal == "gnome-terminal" {
                        "--"
                    } else {
                        "-e"
                    };
                    if let Ok(mut child) = tokio::process::Command::new(binary)
                        .arg(arg)
                        .arg("/usr/bin/env")
                        .args(env.iter().map(|(key, value)| format!("{key}={value}")))
                        .arg(&file)
                        .current_dir(&home)
                        .env_clear()
                        .envs(process::child_environment())
                        .spawn()
                    {
                        tauri::async_runtime::spawn(async move {
                            let _ = child.wait().await;
                        });
                        opened = true;
                        break;
                    }
                }
            }
            #[cfg(target_os = "macos")]
            if !opened {
                if let Ok(open_bin) = process::system_executable("open") {
                    if let Ok(mut child) = tokio::process::Command::new(open_bin)
                        .arg("-a")
                        .arg("Terminal")
                        .arg(&file)
                        .current_dir(&home)
                        .env_clear()
                        .envs(process::child_environment())
                        .envs(env.iter())
                        .spawn()
                    {
                        tauri::async_runtime::spawn(async move {
                            let _ = child.wait().await;
                        });
                        opened = true;
                    }
                }
            }
            if !opened {
                return Err("Open a terminal and run agy to sign in. Extra accounts use ANTIGRAVITY_GEMINI_DIR and AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1 with the profile in the app data directory.".into());
            }
        }
        Ok(())
    }
    pub async fn import(
        self: &Arc<Self>,
        app: &AppHandle,
        id: &str,
        weeks_n: Option<usize>,
    ) -> Result<(), String> {
        let account = self.account(id).await?;
        if account.provider != "amp" {
            return Err("Select an AMP account.".into());
        }
        if !account.primary
            && !self.data.lock().await.readings.iter().any(|r| {
                r["id"] == account.id
                    && r["error"].is_null()
                    && r["email"]
                        .as_str()
                        .zip(account.email.as_deref())
                        .is_some_and(|(a, b)| a.eq_ignore_ascii_case(b))
            })
        {
            return Err(
                "Refresh this AMP account to confirm its email before importing history.".into(),
            );
        }
        if self.importing.swap(true, Ordering::SeqCst) {
            return Ok(());
        }
        let _guard = AtomicResetGuard(&self.importing);
        notify(app, self).await;
        let requested_weeks = weeks_n.unwrap_or(8).clamp(8, 26);
        let result = async {
            let executable = self.executable(&account).await?;
            let env = self.env(&account).await?;
            let mut dirty = false;
            let outcome: Result<(), String> = async {
                for (start, end) in model::weeks_count(requested_weeks) {
                    let now = Utc::now();
                    let start_text = start.to_rfc3339_opts(SecondsFormat::Millis, true);
                    let cached = self
                        .data
                        .lock()
                        .await
                        .amp_reports
                        .iter()
                        .find(|r| r["id"] == id && r["start"] == start_text)
                        .cloned();
                    if cached
                        .as_ref()
                        .map(|r| {
                            model::millis(&r["end"])
                                .is_some_and(|cached_end| cached_end >= end.timestamp_millis())
                                || model::millis(&r["retrievedAt"])
                                    .is_some_and(|t| now.timestamp_millis() - t < 3_600_000)
                        })
                        .unwrap_or(false)
                    {
                        continue;
                    }
                    let clamped_end = end.min(now);
                    let args = vec![
                        "usage".into(),
                        "--details".into(),
                        "--no-color".into(),
                        "--start".into(),
                        start_text.clone(),
                        "--end".into(),
                        clamped_end.to_rfc3339_opts(SecondsFormat::Millis, true),
                    ];
                    let output = process::run(&executable, &args, &env).await?;
                    let report = providers::amp_week(&output, start, clamped_end, id)?;
                    let mut data = self.data.lock().await;
                    data.amp_reports.retain(|r| {
                        !(r["id"] == id && r["start"] == start_text)
                            && model::millis(&r["start"])
                                .map(|t| t > now.timestamp_millis() - 53 * 604_800_000)
                                .unwrap_or(false)
                    });
                    data.amp_reports.push(report);
                    data.history_revision = data.history_revision.wrapping_add(1);
                    data.history_dirty = true;
                    dirty = true;
                    drop(data);
                    notify(app, self).await;
                }
                Ok(())
            }
            .await;
            if dirty {
                self.flush_history().await?;
            }
            outcome
        }
        .await;
        drop(_guard);
        notify(app, self).await;
        result
    }
    async fn refresh_billing(&self, app: &AppHandle, account: &Account) {
        let mut attempts = self.billing_refreshes.lock().await;
        if attempts
            .get(&account.id)
            .is_some_and(|at| at.elapsed() < Duration::from_secs(900))
        {
            return;
        }
        attempts.insert(account.id.clone(), std::time::Instant::now());
        drop(attempts);
        if let Ok(profile) = self.web_profile(account).await {
            let _ = open_billing(app, account, profile).await;
        }
    }
    pub async fn shutdown(&self) {
        let _ = self.flush_history().await;
        let clients: Vec<_> = self
            .clients
            .lock()
            .await
            .drain()
            .map(|(_, client)| client)
            .collect();
        let mut tasks = tokio::task::JoinSet::new();
        for client in clients {
            tasks.spawn(async move {
                let _ = tokio::time::timeout(Duration::from_secs(2), async {
                    client.lock().await.stop().await;
                })
                .await;
            });
        }
        while tasks.join_next().await.is_some() {}
    }
}
pub fn auth_url_allowed(value: &str) -> bool {
    tauri::Url::parse(value)
        .ok()
        .map(|u| {
            u.scheme() == "https"
                && ordinary_origin(&u)
                && matches!(
                    u.host_str(),
                    Some("auth.openai.com" | "login.openai.com" | "auth0.openai.com")
                )
        })
        .unwrap_or(false)
}
fn ordinary_origin(url: &tauri::Url) -> bool {
    url.username().is_empty() && url.password().is_none() && url.port().is_none()
}
pub fn dashboard_url(url: &tauri::Url) -> bool {
    let local = if cfg!(windows) {
        url.scheme() == "http" && url.host_str() == Some("tauri.localhost")
    } else {
        url.scheme() == "tauri" && url.host_str() == Some("localhost")
    };
    local && ordinary_origin(url) && matches!(url.path(), "/" | "/index.html")
}
pub fn provider_url(url: &tauri::Url, grok: bool) -> bool {
    url.scheme() == "https"
        && ordinary_origin(url)
        && match url.host_str() {
            Some(
                "accounts.google.com"
                | "appleid.apple.com"
                | "account.apple.com"
                | "login.microsoftonline.com"
                | "device.login.microsoftonline.com"
                | "certauth.login.microsoftonline.com"
                | "login.microsoft.com"
                | "login.live.com"
                | "login.windows.net"
                | "sts.windows.net"
                | "autologon.microsoftazuread-sso.com"
                | "enterpriseregistration.windows.net"
                | "login.microsoftonline.us"
                | "login-us.microsoftonline.com"
                | "login.partner.microsoftonline.cn"
                | "login.chinacloudapi.cn",
            ) => true,
            Some(
                "claude.ai"
                | "sso.claude.com"
                | "auth.anthropic.com"
                | "api.workos.com"
                | "auth.workos.com",
            ) => !grok,
            Some("grok.com" | "accounts.x.ai" | "auth.x.ai" | "x.com" | "api.x.com") => grok,
            _ => false,
        }
}
fn page_url(url: &tauri::Url, host: &str, path: &str) -> bool {
    url.scheme() == "https"
        && ordinary_origin(url)
        && url.host_str() == Some(host)
        && (url.path().strip_suffix('/').unwrap_or(url.path()) == path
            || (host == "claude.ai"
                && path == "/settings/usage"
                && url.path() != "/settings"
                && !url.path().starts_with("/settings/")
                && matches!(
                    url.fragment(),
                    Some(
                        "settings/usage"
                            | "/settings/usage"
                            | "settings/usage/"
                            | "/settings/usage/"
                    )
                )))
}
pub fn main_only(window: &WebviewWindow) -> Result<(), String> {
    if window.label() == "main" && window.url().is_ok_and(|url| dashboard_url(&url)) {
        Ok(())
    } else {
        Err("Only the local dashboard can run this action.".into())
    }
}
pub async fn notify(app: &AppHandle, backend: &Backend) {
    notify_inner(app, backend, true).await;
}

pub async fn notify_if_changed(app: &AppHandle, backend: &Backend) {
    notify_inner(app, backend, false).await;
}

async fn notify_inner(app: &AppHandle, backend: &Backend, force_emit: bool) {
    let now = Utc::now();
    let local_agents = backend.local_agents.lock().await.clone();
    let (count, tooltip, alerts, fast_snap_path, fast_snap_val) = {
        let data = backend.data.lock().await;
        let count = model::badge_count(&data.readings, &data.saved.settings);
        let pressure = model::highest_pressure_label(&data.readings, &data.saved.settings, now);
        let tooltip = match (pressure, count) {
            (Some(p), c) if c > 0 => format!("PULSARBAR · {p} · {c} insights"),
            (Some(p), _) => format!("PULSARBAR · {p}"),
            (None, c) if c > 0 => format!("PULSARBAR · {c} insights"),
            _ => "PULSARBAR".into(),
        };
        let alerts = backend
            .alert_evaluator
            .lock()
            .await
            .evaluate(&data.readings, &data.saved.settings, now);
        let snap_val = model::build_fast_snapshot(&data, local_agents.as_ref(), now);
        let snap_path = data.root.join("latest-snapshot.json");
        (count, tooltip, alerts, snap_path, snap_val)
    };
    let prev = backend.last_tray_count.swap(count, Ordering::Relaxed);
    let tooltip_changed = {
        let mut last = backend.last_tray_tooltip.lock().await;
        if *last != tooltip {
            *last = tooltip.clone();
            true
        } else {
            false
        }
    };
    if force_emit || prev != count || tooltip_changed || !alerts.is_empty() {
        let _ = app.emit_to("main", "update", ());
    }
    if prev != count || tooltip_changed {
        if let Some(tray) = app.tray_by_id("ai-bar") {
            let _ = tray.set_tooltip(Some(tooltip));
            if prev == usize::MAX || (prev > 0) != (count > 0) {
                let _ = tray.set_icon(Some(crate::tray_icon(count > 0)));
            }
        }
    }
    // Diff-gate writing tiny latest-snapshot.json (~1 KB) for <2ms CLI & Raycast reads.
    let mut compare_val = fast_snap_val.clone();
    if let Some(obj) = compare_val.as_object_mut() {
        obj.remove("updatedAt");
    }
    if let Ok(fp) = serde_json::to_string(&compare_val) {
        let should_write = {
            let mut last = backend.last_fast_snapshot.lock().await;
            if *last != fp {
                *last = fp;
                true
            } else {
                false
            }
        };
        if should_write {
            tauri::async_runtime::spawn_blocking(move || {
                let _ = model::atomic(&fast_snap_path, &fast_snap_val);
            });
        }
    }
    for alert in alerts {
        send_desktop_notification(alert.title, alert.body);
    }
}

fn sanitize_notification_text(s: &str) -> String {
    s.chars()
        .filter(|c| !c.is_control())
        .take(240)
        .collect()
}

fn send_desktop_notification(title: String, body: String) {
    let title = sanitize_notification_text(&title);
    let body = sanitize_notification_text(&body);
    tauri::async_runtime::spawn_blocking(move || {
        #[cfg(target_os = "linux")]
        {
            if let Ok(bin) = process::system_executable("notify-send") {
                let _ = std::process::Command::new(bin)
                    .env_clear()
                    .envs(process::child_environment())
                    .args(["--app-name=PULSARBAR", "--", &title, &body])
                    .stdin(std::process::Stdio::null())
                    .stdout(std::process::Stdio::null())
                    .stderr(std::process::Stdio::null())
                    .status();
            }
        }
        #[cfg(target_os = "macos")]
        {
            if let Ok(bin) = process::system_executable("osascript") {
                let _ = std::process::Command::new(bin)
                    .env_clear()
                    .envs(process::child_environment())
                    .args([
                        "-e",
                        "on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run",
                        "--",
                        &title,
                        &body,
                    ])
                    .stdin(std::process::Stdio::null())
                    .stdout(std::process::Stdio::null())
                    .stderr(std::process::Stdio::null())
                    .status();
            }
        }
        #[cfg(target_os = "windows")]
        {
            use std::os::windows::process::CommandExt;
            if let Ok(bin) = process::system_executable("powershell") {
                let script = concat!(
                    "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null;",
                    "$t = [Windows.UI.Notifications.ToastNotificationManager]::GetTemplateContent([Windows.UI.Notifications.ToastTemplateType]::ToastText02);",
                    "$nodes = $t.GetElementsByTagName('text');",
                    "$nodes.Item(0).AppendChild($t.CreateTextNode($env:PULSARBAR_NOTIFY_TITLE)) | Out-Null;",
                    "$nodes.Item(1).AppendChild($t.CreateTextNode($env:PULSARBAR_NOTIFY_BODY)) | Out-Null;",
                    "[Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier('PULSARBAR').Show([Windows.UI.Notifications.ToastNotification]::new($t));"
                );
                let _ = std::process::Command::new(bin)
                    .env_clear()
                    .envs(process::child_environment())
                    .env("PULSARBAR_NOTIFY_TITLE", &title)
                    .env("PULSARBAR_NOTIFY_BODY", &body)
                    .creation_flags(0x0800_0000)
                    .args(["-NoProfile", "-NonInteractive", "-Command", script])
                    .stdin(std::process::Stdio::null())
                    .stdout(std::process::Stdio::null())
                    .stderr(std::process::Stdio::null())
                    .status();
            }
        }
    });
}

const BILLING_SCRIPT: &str = include_str!("../../app/billing-renewal.js");
const CLAUDE_SCRIPT: &str = include_str!("claude-usage.js");
const GROK_SCRIPT: &str = include_str!("grok-usage.js");

fn claude_script_with_nonce(nonce: &str) -> String {
    CLAUDE_SCRIPT.replace("pulsarbar.claude.identity", nonce)
}

// Read the result directly from the WebView, never through navigation URLs.
// Check the exact page both inside the script and before and after evaluation.
async fn read_page(window: &WebviewWindow, host: &str, path: &str, script: &str) -> Option<Value> {
    let expected = || window.url().is_ok_and(|url| page_url(&url, host, path));
    if !expected() {
        return None;
    }
    let (tx, mut rx) = tokio::sync::mpsc::channel(1);
    window
        .eval_with_callback(script, move |result| {
            if result.len() <= 256_000 {
                let _ = tx.try_send(result);
            }
        })
        .ok()?;
    let json = tokio::time::timeout(Duration::from_secs(3), rx.recv())
        .await
        .ok()??;
    if !expected() {
        return None;
    }
    Some(serde_json::from_str(&json).unwrap_or(Value::Null))
}

pub(crate) fn verified_renewal<'a>(account: &Account, value: &'a Value) -> Option<&'a str> {
    if !account.primary {
        let expected = account.email.as_deref().filter(|email| !email.is_empty())?;
        if !value["email"].as_str()?.eq_ignore_ascii_case(expected) {
            return None;
        }
    }
    value["date"].as_str().filter(|s| s.len() == 10)
}

async fn open_billing(app: &AppHandle, account: &Account, profile: PathBuf) -> Result<(), String> {
    let (host, path) = match account.provider.as_str() {
        "claude" => ("claude.ai", "/settings/billing"),
        "grok" => ("grok.com", "/dashboard/billing"),
        _ => return Ok(()),
    };
    let label = format!("billing-{}", account.id);
    let app_copy = app.clone();
    let account = account.clone();
    let (tx, rx) = tokio::sync::oneshot::channel();
    app.run_on_main_thread(move || {
        let result = (|| {
            if app_copy.get_webview_window(&label).is_some() { return Ok(()); }
            let window = WebviewWindowBuilder::new(&app_copy, &label, WebviewUrl::External(tauri::Url::parse(&format!("https://{host}{path}")).unwrap()))
                .title("PULSARBAR billing metadata")
                .focused(false).visible(false).inner_size(1000., 800.).data_directory(profile)
                .on_new_window(|_, _| tauri::webview::NewWindowResponse::Deny)
                .on_download(|_, _| false)
                .on_navigation(move |url| page_url(url, host, path))
                .on_page_load(move |window, payload| {
                    if payload.event() != PageLoadEvent::Finished || !page_url(payload.url(), host, path) { return; }
                    let account = account.clone();
                    let poll_label = format!("billing-{}", account.id);
                    tauri::async_runtime::spawn(async move {
                        let app = window.app_handle();
                        let backend = app.state::<Arc<Backend>>().inner().clone();
                        let gen_id = backend.next_poll_generation(&poll_label).await;
                        let billing_nonce = format!("pb-{}", uuid::Uuid::new_v4());
                        let claude_identity_script = claude_script_with_nonce(&billing_nonce);
                        let identity = if account.primary {
                            "null"
                        } else if host == "claude.ai" {
                            claude_identity_script.as_str()
                        } else {
                            GROK_SCRIPT
                        };
                        let script = format!(r#"(() => {{
                            if(location.origin !== 'https://{host}' || location.pathname.replace(/\/$/, '') !== '{path}') return null;
                            const identity = {identity};
                            const extract = (() => {{ const globalThis = {{}}; {BILLING_SCRIPT} return globalThis.PulsarBilling.extract; }})();
                            const date = extract((document.querySelector('main') || document.body)?.innerText?.slice(0,32000));
                            if (!date) return null;
                            return {{date,email:identity?.email}};
                        }})()"#);
                        for _ in 0..20 {
                            if !backend.is_current_poll_generation(&poll_label, gen_id).await { return; }
                            let Some(value) = read_page(&window, host, path, &script).await else { break; };
                            if !backend.is_current_poll_generation(&poll_label, gen_id).await { return; }
                            if let Some(date) = verified_renewal(&account, &value) {
                                let recorded = backend.data.lock().await.record_renewal(&account.id, date).unwrap_or(false);
                                if recorded { notify(app, &backend).await; }
                                let _ = window.close();
                                break;
                            }
                            tokio::time::sleep(Duration::from_millis(500)).await;
                        }
                    });
                }).build().map_err(|_| "Could not open billing metadata.")?;
            tauri::async_runtime::spawn(async move {
                tokio::time::sleep(Duration::from_secs(12)).await;
                let _ = window.close();
            });
            Ok(())
        })();
        let _ = tx.send(result);
    }).map_err(|_| "Could not open billing metadata.")?;
    rx.await
        .map_err(|_| "Billing window unavailable.".to_string())?
}

async fn open_claude(app: &AppHandle, account: &Account, visible: bool) -> Result<(), String> {
    let grok = account.provider == "grok";
    let usage_url = if grok {
        "https://grok.com/dashboard/usage"
    } else {
        "https://claude.ai/settings/usage"
    };
    let label = format!("{}-{}", account.provider, account.id);
    let app = app.clone();
    let account = account.clone();
    let backend = app.state::<Arc<Backend>>().inner().clone();
    let profile = backend.web_profile(&account).await?;
    let (tx, rx) = tokio::sync::oneshot::channel();
    let app_copy = app.clone();
    let host = if grok { "grok.com" } else { "claude.ai" };
    app.run_on_main_thread(move || {
        let result = (|| {
            if let Some(window) = app_copy.get_webview_window(&label) {
                if visible {
                    let _ = window.show();
                    let _ = window.set_focus();
                }
                let on_sso = window
                    .url()
                    .is_ok_and(|url| url.host_str() != Some(host));
                if visible || !on_sso {
                    window
                        .navigate(tauri::Url::parse(usage_url).unwrap())
                        .map_err(|e| e.to_string())?;
                }
                return Ok(());
            }
            let claude_nonce = format!("pb-{}", uuid::Uuid::new_v4());
            let (host, path, script) = if grok {
                ("grok.com", "/dashboard/usage", GROK_SCRIPT.to_string())
            } else {
                ("claude.ai", "/settings/usage", claude_script_with_nonce(&claude_nonce))
            };
            let builder = WebviewWindowBuilder::new(
                &app_copy,
                &label,
                WebviewUrl::External(tauri::Url::parse(usage_url).unwrap()),
            )
            .title(if grok {
                "Connect Grok · PULSARBAR"
            } else {
                "Connect Claude · PULSARBAR"
            })
            .inner_size(1000., 800.)
            .visible(visible)
            .data_directory(profile)
            .on_new_window(|_, _| tauri::webview::NewWindowResponse::Deny)
            .on_download(|_, _| false)
            .on_navigation(move |url| provider_url(url, grok))
            .on_page_load(move |window, payload| {
                if payload.event() != PageLoadEvent::Finished {
                    return;
                }
                if !grok
                    && page_url(payload.url(), host, "/new")
                    && !page_url(payload.url(), host, path)
                {
                    let _ = window.navigate(tauri::Url::parse(usage_url).unwrap());
                    return;
                }
                if !page_url(payload.url(), host, path) {
                    return;
                }
                let account = account.clone();
                let poll_label = label.clone();
                let script = script.clone();
                tauri::async_runtime::spawn(async move {
                    let app = window.app_handle();
                    let backend = app.state::<Arc<Backend>>().inner().clone();
                    let gen_id = backend.next_poll_generation(&poll_label).await;
                    let mut last = None;
                    let mut hydrated_stable_ticks = 0u8;
                    let mut last_accepted = false;
                    for _ in 0..20 {
                        if !backend.is_current_poll_generation(&poll_label, gen_id).await {
                            return;
                        }
                        let Some(page) = read_page(&window, host, path, &script).await else {
                            break;
                        };
                        if !backend.is_current_poll_generation(&poll_label, gen_id).await {
                            return;
                        }
                        if page.is_object() && last.as_ref() != Some(&page) {
                            let result = if grok {
                                providers::grok(&page, Utc::now())
                            } else {
                                providers::claude(&page, Utc::now())
                            };
                            last = Some(page);
                            let mut data = backend.data.lock().await;
                            data.set_reading(&account, result);
                            let dirty = data.history_dirty;
                            let accepted = data.readings.iter().any(|r| {
                                r["id"] == account.id
                                    && r["error"].is_null()
                                    && r["windows"]
                                        .as_array()
                                        .is_some_and(|w| !w.is_empty())
                            });
                            drop(data);
                            last_accepted = accepted;
                            hydrated_stable_ticks = 0;
                            if dirty {
                                backend.schedule_history_flush();
                            }
                            notify(app, &backend).await;
                            if accepted {
                                backend.refresh_billing(app, &account).await;
                            }
                        } else if last_accepted {
                            hydrated_stable_ticks = hydrated_stable_ticks.saturating_add(1);
                            if hydrated_stable_ticks >= 2 {
                                break;
                            }
                        }
                        tokio::time::sleep(Duration::from_secs(1)).await;
                    }
                    if !backend.is_current_poll_generation(&poll_label, gen_id).await {
                        return;
                    }
                    if last.is_none() && window.url().is_ok_and(|url| page_url(&url, host, path)) {
                        backend.data.lock().await.set_reading(
                            &account,
                            Err("Open the provider’s English Usage page and refresh.".into()),
                        );
                        notify(app, &backend).await;
                    }
                });
            });
            let window = builder.build().map_err(|e| e.to_string())?;
            let hide = window.clone();
            window.on_window_event(move |event| {
                if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                    api.prevent_close();
                    let _ = hide.hide();
                }
            });
            Ok(())
        })();
        let _ = tx.send(result);
    })
    .map_err(|e| e.to_string())?;
    rx.await
        .map_err(|_| "Claude window did not open".to_string())?
}

#[tauri::command]
pub async fn state(
    window: WebviewWindow,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<Value, String> {
    main_only(&window)?;
    Ok(backend.snapshot().await)
}
#[tauri::command]
pub async fn refresh(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<Value, String> {
    main_only(&window)?;
    let backend = backend.inner().clone();
    backend.refresh(app).await;
    Ok(backend.snapshot().await)
}
#[tauri::command]
pub async fn settings(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
    value: Value,
) -> Result<Value, String> {
    main_only(&window)?;
    backend.data.lock().await.update_settings(value)?;
    notify(&app, &backend).await;
    Ok(backend.snapshot().await)
}
#[tauri::command]
pub async fn connect(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
    id: String,
) -> Result<(), String> {
    main_only(&window)?;
    backend.inner().clone().connect(&app, &id).await
}
#[tauri::command]
pub async fn open_usage(window: WebviewWindow, app: AppHandle, id: String) -> Result<(), String> {
    main_only(&window)?;
    let url = match id.as_str() {
        "claude" => "https://claude.ai/settings/usage",
        "grok" => "https://grok.com/dashboard/usage",
        "codex" => "https://chatgpt.com/codex/settings/usage",
        "gemini" => "https://antigravity.google/",
        "amp" => "https://ampcode.com/settings",
        _ => return Err("Unknown provider".into()),
    };
    app.opener()
        .open_url(url, None::<String>)
        .map_err(|_| "Could not open usage page".into())
}
#[tauri::command]
pub async fn choose_cli(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
    id: String,
) -> Result<(), String> {
    main_only(&window)?;
    if !model::PROVIDERS.contains(&id.as_str()) || id == "claude" || id == "grok" {
        return Err("Invalid CLI provider".into());
    }
    if backend.dialog_open.swap(true, Ordering::SeqCst) {
        return Ok(());
    }
    let _dialog_guard = AtomicResetGuard(&backend.dialog_open);
    let app_copy = app.clone();
    let picked = tauri::async_runtime::spawn_blocking(move || {
        app_copy
            .dialog()
            .file()
            .set_title("Choose provider CLI executable")
            .blocking_pick_file()
    })
    .await;
    drop(_dialog_guard);
    if let Some(file) = picked.map_err(|_| "Could not choose executable")? {
        let path = file
            .into_path()
            .map_err(|_| "Select a local executable file")?;
        let service = if id == "gemini" { "agy" } else { id.as_str() };
        process::executable(
            service,
            Some(path.to_str().ok_or("Invalid executable path")?),
        )?;
        let mut data = backend.data.lock().await;
        let old_commands = data.saved.settings["commands"].clone();
        data.saved.settings["commands"][&id] = json!(path);
        if let Err(error) = data.save() {
            data.saved.settings["commands"] = old_commands;
            return Err(error);
        }
        drop(data);
        let clients: Vec<_> = backend
            .clients
            .lock()
            .await
            .drain()
            .map(|(_, client)| client)
            .collect();
        for client in clients {
            client.lock().await.stop().await;
        }
        notify(&app, &backend).await;
    }
    let _ = window.show();
    let _ = window.set_focus();
    Ok(())
}
#[tauri::command]
pub async fn add_account(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
    value: Value,
) -> Result<Value, String> {
    main_only(&window)?;
    let provider = value["provider"].as_str().ok_or("Select a provider")?;
    let email = value["email"].as_str().unwrap_or("").trim();
    if !model::PROVIDERS.contains(&provider)
        || email.len() > 320
        || email.chars().any(char::is_control)
        || !EMAIL_RE.is_match(email)
    {
        return Err("Enter a valid provider and account email.".into());
    }
    let id = uuid::Uuid::new_v4().to_string();
    if provider == "amp" {
        let token = ZeroizingString(
            value["token"]
                .as_str()
                .map(str::trim)
                .filter(|s| !s.is_empty() && s.len() <= 8192 && !s.chars().any(char::is_control))
                .ok_or("Enter a valid AMP access token.")?
                .to_string(),
        );
        let secret_id = id.clone();
        tauri::async_runtime::spawn_blocking(move || {
            keyring::Entry::new("com.taylor.aibar.desktop", &secret_id)
                .and_then(|entry| entry.set_password(&token.0))
        })
        .await
        .map_err(|_| "Credential store unavailable.")?
        .map_err(|_| {
            "Set up or unlock the system keyring before saving an AMP token. No plaintext token was saved."
        })?;
    }
    let account = Account {
        id: id.clone(),
        provider: provider.into(),
        primary: false,
        email: Some(email.into()),
        profile_path: None,
    };
    let mut data = backend.data.lock().await;
    if let Err(error) = data.add_account(account) {
        drop(data);
        if provider == "amp" {
            let removed = tauri::async_runtime::spawn_blocking(move || {
                keyring::Entry::new("com.taylor.aibar.desktop", &id)
                    .and_then(|entry| entry.delete_credential())
            })
            .await;
            if !matches!(removed, Ok(Ok(()))) {
                return Err("Account could not be saved. Remove the unused AMP token from your system credential store.".into());
            }
        }
        return Err(error);
    }
    drop(data);
    if let Err(error) = backend.inner().clone().connect(&app, &id).await {
        let remove_err = backend.data.lock().await.remove_account(&id).err();
        let mut cleanup_warning = remove_err.is_some();
        if provider == "amp" {
            let secret_id = id.clone();
            let removed = tauri::async_runtime::spawn_blocking(move || {
                keyring::Entry::new("com.taylor.aibar.desktop", &secret_id)
                    .and_then(|entry| entry.delete_credential())
            })
            .await;
            if !matches!(removed, Ok(Ok(()))) {
                cleanup_warning = true;
            }
        }
        notify(&app, &backend).await;
        if cleanup_warning {
            return Err(format!(
                "{error} Also verify any unused account entry or AMP token was removed."
            ));
        }
        return Err(error);
    }
    notify(&app, &backend).await;
    Ok(backend.snapshot().await)
}
#[tauri::command]
pub async fn history_import(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
    id: String,
    weeks: Option<usize>,
) -> Result<(), String> {
    main_only(&window)?;
    backend.inner().clone().import(&app, &id, weeks).await
}
#[tauri::command]
pub async fn history_overview(
    window: WebviewWindow,
    backend: tauri::State<'_, Arc<Backend>>,
    weeks: Option<usize>,
) -> Result<Value, String> {
    main_only(&window)?;
    let count = weeks.unwrap_or(12).clamp(1, 26);
    Ok(backend.data.lock().await.history_overview(count))
}
#[tauri::command]
pub async fn history_detail(
    window: WebviewWindow,
    backend: tauri::State<'_, Arc<Backend>>,
    account_id: String,
    window_id: Option<String>,
    weeks: Option<usize>,
    selected_week: Option<String>,
) -> Result<Value, String> {
    main_only(&window)?;
    let count = weeks.unwrap_or(12).clamp(1, 26);
    Ok(backend.data.lock().await.history_detail(
        &account_id,
        window_id.as_deref(),
        count,
        selected_week.as_deref(),
    ))
}
#[tauri::command]
pub async fn export_history(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
    format: String,
    account_id: Option<String>,
    window_id: Option<String>,
    weeks: Option<usize>,
) -> Result<Option<String>, String> {
    main_only(&window)?;
    let fmt = match format.as_str() {
        "csv" | "json" => format.as_str(),
        _ => return Err("Unsupported export format.".into()),
    };
    let count = weeks.unwrap_or(26).clamp(1, 26);
    let payload: Vec<u8> = {
        let data = backend.data.lock().await;
        if fmt == "csv" {
            data.export_history_csv(account_id.as_deref(), window_id.as_deref(), count)
                .into_bytes()
        } else {
            serde_json::to_vec_pretty(&data.export_history_json(count))
                .map_err(|_| "Could not encode history export.".to_string())?
        }
    };
    if backend.dialog_open.swap(true, Ordering::SeqCst) {
        return Ok(None);
    }
    let _dialog_guard = AtomicResetGuard(&backend.dialog_open);
    let app_copy = app.clone();
    let default_name = format!("pulsarbar-history-{count}w.{fmt}");
    let ext = fmt.to_string();
    let picked = tauri::async_runtime::spawn_blocking(move || {
        app_copy
            .dialog()
            .file()
            .set_title("Export PULSARBAR usage history")
            .set_file_name(&default_name)
            .add_filter(ext.to_ascii_uppercase(), &[ext.as_str()])
            .blocking_save_file()
    })
    .await;
    drop(_dialog_guard);
    let saved = if let Some(file) = picked.map_err(|_| "Could not open save dialog.")? {
        let path = file
            .into_path()
            .map_err(|_| "Select a local file path to save the export.")?;
        let display = path
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "export".into());
        tauri::async_runtime::spawn_blocking(move || {
            if let Ok(meta) = path.symlink_metadata() {
                if meta.file_type().is_symlink() || !meta.is_file() {
                    return Err("Refusing to overwrite a symlink or non-regular file.".to_string());
                }
            }
            let temp = path.with_extension(format!("{}.tmp", uuid::Uuid::new_v4()));
            let mut opts = std::fs::OpenOptions::new();
            opts.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                opts.mode(0o600);
            }
            let mut f = opts
                .open(&temp)
                .map_err(|_| "Could not write export file.".to_string())?;
            use std::io::Write;
            let write_res = f
                .write_all(&payload)
                .and_then(|_| f.sync_all())
                .map_err(|_| "Could not save export file.".to_string());
            drop(f);
            if let Err(err) = write_res {
                let _ = std::fs::remove_file(&temp);
                return Err(err);
            }
            if std::fs::rename(&temp, &path).is_err() {
                let _ = std::fs::remove_file(&temp);
                return Err("Could not save export file.".to_string());
            }
            Ok(display)
        })
        .await
        .map_err(|_| "Could not save export file.")??
    } else {
        let _ = window.show();
        let _ = window.set_focus();
        return Ok(None);
    };
    let _ = window.show();
    let _ = window.set_focus();
    Ok(Some(saved))
}
#[tauri::command]
pub async fn reveal_history(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<(), String> {
    main_only(&window)?;
    let root = backend.data.lock().await.root.clone();
    let target = root.join("usage-history.json");
    let open_target = if target.is_file() { target } else { root };
    app.opener()
        .reveal_item_in_dir(open_target)
        .map_err(|_| "Could not reveal local history folder.".into())
}
#[tauri::command]
pub async fn set_launch_at_login(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
    enabled: bool,
) -> Result<Value, String> {
    main_only(&window)?;
    tauri::async_runtime::spawn_blocking(move || apply_launch_at_login(enabled))
        .await
        .map_err(|_| "Could not update launch at login.")??;
    backend.launch_at_login.store(enabled, Ordering::Relaxed);
    notify(&app, &backend).await;
    Ok(backend.snapshot().await)
}
#[tauri::command]
pub async fn check_updates(
    window: WebviewWindow,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<Value, String> {
    main_only(&window)?;
    let current = env!("CARGO_PKG_VERSION");
    #[cfg(debug_assertions)]
    let owner = std::env::var("PULSARBAR_GITHUB_OWNER")
        .ok()
        .or_else(|| option_env!("PULSARBAR_GITHUB_OWNER").map(str::to_string))
        .unwrap_or_default();
    #[cfg(not(debug_assertions))]
    let owner = option_env!("PULSARBAR_GITHUB_OWNER")
        .unwrap_or_default()
        .to_string();
    let owner = owner.trim().to_string();
    let repo = "pulsarbar";
    if !model::valid_github_slug(&owner) {
        return Ok(json!({"status": "unconfigured", "current": current}));
    }
    let curl = tauri::async_runtime::spawn_blocking(|| process::system_executable("curl"))
        .await
        .map_err(|_| "Update check unavailable.")?
        .map_err(|_| "HTTPS client unavailable for update check.")?;
    let endpoint = format!("https://api.github.com/repos/{owner}/{repo}/releases/latest");
    // `-q` MUST be the first argument so curl ignores ~/.curlrc / _curlrc.
    let args = vec![
        "-q".into(),
        "--proto".into(),
        "=https".into(),
        "--tlsv1.2".into(),
        "--max-redirs".into(),
        "0".into(),
        "--max-time".into(),
        "10".into(),
        "--max-filesize".into(),
        "524288".into(),
        "--silent".into(),
        "--show-error".into(),
        "--fail".into(),
        "--header".into(),
        "Accept: application/vnd.github+json".into(),
        "--header".into(),
        "User-Agent: PULSARBAR-Desktop".into(),
        endpoint,
    ];
    let text = match process::run(&curl, &args, &HashMap::new()).await {
        Ok(text) => text,
        Err(_) => {
            return Ok(json!({"status": "unavailable", "current": current, "message": "Could not reach GitHub Releases."}));
        }
    };
    let verified = model::validate_release_response(text.as_bytes(), &owner, repo, current);
    if let Some(url) = verified["url"].as_str() {
        *backend.verified_release_url.lock().await = Some(url.to_string());
    }
    Ok(verified)
}
#[tauri::command]
pub async fn open_release(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<(), String> {
    main_only(&window)?;
    let url = backend
        .verified_release_url
        .lock()
        .await
        .clone()
        .ok_or("No verified release link available. Check for updates first.")?;
    app.opener()
        .open_url(&url, None::<String>)
        .map_err(|_| "Could not open release page.".into())
}
#[tauri::command]
pub async fn import_history_file(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<Option<Value>, String> {
    main_only(&window)?;
    if backend.dialog_open.swap(true, Ordering::SeqCst) {
        return Ok(None);
    }
    let _dialog_guard = AtomicResetGuard(&backend.dialog_open);
    let app_copy = app.clone();
    let picked = tauri::async_runtime::spawn_blocking(move || {
        app_copy
            .dialog()
            .file()
            .set_title("Import & merge PULSARBAR usage history JSON")
            .add_filter("JSON", &["json"])
            .blocking_pick_file()
    })
    .await;
    drop(_dialog_guard);
    let outcome = if let Some(file) = picked.map_err(|_| "Could not open file picker.")? {
        let path = file
            .into_path()
            .map_err(|_| "Select a local JSON file to import.")?;
        let bytes = tauri::async_runtime::spawn_blocking(move || -> Result<Vec<u8>, String> {
            use std::io::Read;
            let (file, file_len) = process::safe_open_readonly(&path, Some(64 * 1024 * 1024))
                .ok_or_else(|| {
                    "Refusing to import from a symlink, non-regular, or oversized file."
                        .to_string()
                })?;
            if file_len == 0 {
                return Err("Import file is empty.".into());
            }
            let mut buf = Vec::with_capacity((file_len.min(64 * 1024 * 1024)) as usize);
            file.take(64 * 1024 * 1024 + 1)
                .read_to_end(&mut buf)
                .map_err(|_| "Could not read import file.".to_string())?;
            if buf.len() > 64 * 1024 * 1024 {
                return Err("Import file exceeds the 64 MB safety limit.".into());
            }
            Ok(buf)
        })
        .await
        .map_err(|_| "Could not read import file.")??;
        let summary = backend.data.lock().await.import_history_bytes(&bytes)?;
        let _ = backend.flush_history().await;
        notify(&app, &backend).await;
        Some(summary)
    } else {
        None
    };
    let _ = window.show();
    let _ = window.set_focus();
    Ok(outcome)
}

#[tauri::command]
pub async fn save_openrouter_key(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
    key: String,
) -> Result<Value, String> {
    main_only(&window)?;
    let raw = ZeroizingString(key);
    let trimmed = ZeroizingString(raw.0.trim().to_string());
    drop(raw);
    if trimmed.0.is_empty()
        || trimmed.0.len() > 4096
        || trimmed
            .0
            .chars()
            .any(|c| c.is_control() || c == '"' || c == '\\')
    {
        return Err("Enter a valid OpenRouter API key.".into());
    }
    let secret = trimmed;
    tauri::async_runtime::spawn_blocking(move || {
        keyring::Entry::new("com.taylor.aibar.openrouter", "default")
            .and_then(|e| e.set_password(&secret.0))
            .map_err(|_| "Could not store OpenRouter key in the OS credential store.".to_string())
    })
    .await
    .map_err(|_| "Credential store unavailable.")??;
    backend.openrouter_configured.store(true, Ordering::Relaxed);
    *backend.openrouter_error.lock().await = None;
    backend.refresh_openrouter().await;
    notify(&app, &backend).await;
    Ok(backend.snapshot().await)
}

#[tauri::command]
pub async fn remove_openrouter_key(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<Value, String> {
    main_only(&window)?;
    let _ = tauri::async_runtime::spawn_blocking(|| {
        if let Ok(e) = keyring::Entry::new("com.taylor.aibar.openrouter", "default") {
            let _ = e.delete_credential();
        }
    })
    .await;
    backend.openrouter_configured.store(false, Ordering::Relaxed);
    *backend.openrouter.lock().await = None;
    *backend.openrouter_error.lock().await = None;
    notify(&app, &backend).await;
    Ok(backend.snapshot().await)
}

#[tauri::command]
pub async fn set_always_on_top(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
    pinned: bool,
) -> Result<Value, String> {
    main_only(&window)?;
    backend.pinned.store(pinned, Ordering::SeqCst);
    let _ = window.set_always_on_top(pinned);
    notify(&app, &backend).await;
    Ok(backend.snapshot().await)
}

#[tauri::command]
pub async fn weekly_digest(
    window: WebviewWindow,
    backend: tauri::State<'_, Arc<Backend>>,
    weeks: Option<usize>,
) -> Result<String, String> {
    main_only(&window)?;
    let count = weeks.unwrap_or(12).clamp(1, 26);
    let agents = backend.local_agents.lock().await.clone();
    let d = backend.data.lock().await;
    Ok(model::weekly_markdown_digest(&d, count, agents.as_ref()))
}

#[tauri::command]
pub async fn export_calendar_ics(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<Option<String>, String> {
    main_only(&window)?;
    let now = Utc::now();
    let ics = {
        let d = backend.data.lock().await;
        let events = model::upcoming_events(&d, now, 24);
        if events.is_empty() {
            return Err("No upcoming resets or billing renewals to export.".into());
        }
        model::export_calendar_ics(&events, now).into_bytes()
    };
    if backend.dialog_open.swap(true, Ordering::SeqCst) {
        return Ok(None);
    }
    let _dialog_guard = AtomicResetGuard(&backend.dialog_open);
    let app_copy = app.clone();
    let picked = tauri::async_runtime::spawn_blocking(move || {
        app_copy
            .dialog()
            .file()
            .set_title("Export PULSARBAR reset & renewal reminders")
            .set_file_name("pulsarbar-resets-renewals.ics")
            .add_filter("Calendar (ICS)", &["ics"])
            .blocking_save_file()
    })
    .await;
    drop(_dialog_guard);
    let saved = if let Some(file) = picked.map_err(|_| "Could not open save dialog.")? {
        let path = file
            .into_path()
            .map_err(|_| "Select a local file path to save the calendar.")?;
        let display = path
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_else(|| "pulsarbar.ics".into());
        tauri::async_runtime::spawn_blocking(move || {
            if let Ok(meta) = path.symlink_metadata() {
                if meta.file_type().is_symlink() || !meta.is_file() {
                    return Err("Refusing to overwrite a symlink or non-regular file.".to_string());
                }
            }
            let temp = path.with_extension(format!("{}.tmp", uuid::Uuid::new_v4()));
            let mut opts = std::fs::OpenOptions::new();
            opts.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                opts.mode(0o600);
            }
            let mut f = opts
                .open(&temp)
                .map_err(|_| "Could not write calendar file.".to_string())?;
            use std::io::Write;
            let res = f.write_all(&ics).and_then(|_| f.sync_all());
            drop(f);
            if res.is_err() || std::fs::rename(&temp, &path).is_err() {
                let _ = std::fs::remove_file(&temp);
                return Err("Could not save calendar file.".into());
            }
            Ok(display)
        })
        .await
        .map_err(|_| "Could not save calendar file.")??
    } else {
        let _ = window.show();
        let _ = window.set_focus();
        return Ok(None);
    };
    let _ = window.show();
    let _ = window.set_focus();
    Ok(Some(saved))
}

#[tauri::command]
pub async fn choose_sync_folder(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<Value, String> {
    main_only(&window)?;
    if backend.dialog_open.swap(true, Ordering::SeqCst) {
        return Ok(backend.snapshot().await);
    }
    let _dialog_guard = AtomicResetGuard(&backend.dialog_open);
    let app_copy = app.clone();
    let picked = tauri::async_runtime::spawn_blocking(move || {
        app_copy
            .dialog()
            .file()
            .set_title("Choose synced folder for multi-machine history merge")
            .blocking_pick_folder()
    })
    .await;
    drop(_dialog_guard);
    if let Some(folder) = picked.map_err(|_| "Could not open folder picker.")? {
        let path = folder
            .into_path()
            .map_err(|_| "Select a local directory.")?;
        let meta = std::fs::symlink_metadata(&path)
            .map_err(|_| "Could not inspect selected folder.")?;
        if meta.file_type().is_symlink() || !meta.is_dir() {
            return Err("Sync folder must be a real directory (symlinks are rejected).".into());
        }
        {
            let mut d = backend.data.lock().await;
            d.saved.settings["syncFolder"] = json!(path.to_string_lossy());
            d.save()?;
        }
        backend.sync_folder_if_due(true).await;
        notify(&app, &backend).await;
    }
    let _ = window.show();
    let _ = window.set_focus();
    Ok(backend.snapshot().await)
}

#[tauri::command]
pub async fn sync_history_folder(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<Value, String> {
    main_only(&window)?;
    backend.sync_folder_if_due(true).await;
    notify(&app, &backend).await;
    Ok(backend.snapshot().await)
}

#[tauri::command]
pub async fn clear_sync_folder(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
) -> Result<Value, String> {
    main_only(&window)?;
    {
        let mut d = backend.data.lock().await;
        d.saved.settings["syncFolder"] = json!("");
        d.save()?;
    }
    *backend.sync_status.lock().await = None;
    notify(&app, &backend).await;
    Ok(backend.snapshot().await)
}

#[tauri::command]
pub async fn snooze_account(
    window: WebviewWindow,
    app: AppHandle,
    backend: tauri::State<'_, Arc<Backend>>,
    id: String,
    until_ms: Option<i64>,
) -> Result<Value, String> {
    main_only(&window)?;
    {
        let mut d = backend.data.lock().await;
        if !d.saved.accounts.iter().any(|a| a.id == id) {
            return Err("Account not found.".into());
        }
        let mut map = d.saved.settings["snoozedUntil"]
            .as_object()
            .cloned()
            .unwrap_or_default();
        if let Some(ts) = until_ms {
            map.insert(id, json!(ts));
        } else {
            map.remove(&id);
        }
        d.saved.settings["snoozedUntil"] = Value::Object(map);
        d.save()?;
    }
    notify(&app, &backend).await;
    Ok(backend.snapshot().await)
}

#[tauri::command]
pub fn quit(window: WebviewWindow, app: AppHandle) -> Result<(), String> {
    main_only(&window)?;
    app.exit(0);
    Ok(())
}

#[cfg(target_os = "linux")]
fn autostart_path() -> Result<PathBuf, String> {
    let base = std::env::var_os("XDG_CONFIG_HOME")
        .filter(|v| !v.is_empty())
        .map(PathBuf::from)
        .filter(|p| {
            p.is_absolute()
                && !p
                    .components()
                    .any(|c| c == std::path::Component::ParentDir)
        })
        .or_else(|| dirs::home_dir().map(|h| h.join(".config")))
        .ok_or("Config directory unavailable.")?;
    Ok(base.join("autostart").join("pulsarbar.desktop"))
}

#[cfg(target_os = "macos")]
fn autostart_path() -> Result<PathBuf, String> {
    let home = dirs::home_dir().ok_or("Home directory unavailable.")?;
    Ok(home
        .join("Library")
        .join("LaunchAgents")
        .join("com.taylor.aibar.desktop.plist"))
}

#[cfg(any(target_os = "linux", target_os = "macos"))]
fn atomic_write_private_text(path: &std::path::Path, content: &str) -> Result<(), String> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let dir = path.parent().ok_or("Invalid autostart directory.")?;
    let tmp = dir.join(format!(".pulsarbar-{}.tmp", uuid::Uuid::new_v4()));
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&tmp)
        .map_err(|_| "Could not create autostart file.".to_string())?;
    let res = file
        .write_all(content.as_bytes())
        .and_then(|_| file.sync_all());
    drop(file);
    if res.is_err() || std::fs::rename(&tmp, path).is_err() {
        let _ = std::fs::remove_file(&tmp);
        return Err("Could not save autostart file.".into());
    }
    Ok(())
}

pub fn launch_at_login_enabled() -> bool {
    #[cfg(any(target_os = "linux", target_os = "macos"))]
    {
        autostart_path()
            .ok()
            .and_then(|p| p.symlink_metadata().ok())
            .is_some_and(|m| m.is_file() && !m.file_type().is_symlink())
    }
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        let Ok(reg) = process::system_executable("reg") else {
            return false;
        };
        std::process::Command::new(reg)
            .args([
                "query",
                "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run",
                "/v",
                "PULSARBAR",
            ])
            .creation_flags(0x0800_0000)
            .output()
            .is_ok_and(|out| out.status.success())
    }
    #[cfg(not(any(target_os = "linux", target_os = "macos", target_os = "windows")))]
    {
        false
    }
}

fn apply_launch_at_login(enabled: bool) -> Result<(), String> {
    let exe = std::env::current_exe().map_err(|_| "Could not locate PULSARBAR executable.")?;
    let exe_str = exe
        .to_str()
        .filter(|s| !s.is_empty() && !s.contains('"') && !s.chars().any(char::is_control))
        .ok_or("Invalid executable path.")?;
    #[cfg(target_os = "linux")]
    {
        let path = autostart_path()?;
        if !enabled {
            if let Ok(meta) = path.symlink_metadata() {
                if !meta.file_type().is_symlink() {
                    let _ = std::fs::remove_file(&path);
                }
            }
            return Ok(());
        }
        let dir = path.parent().ok_or("Invalid autostart directory.")?;
        std::fs::create_dir_all(dir).map_err(|_| "Could not create autostart directory.")?;
        if dir
            .symlink_metadata()
            .is_ok_and(|m| m.file_type().is_symlink())
            || path
                .symlink_metadata()
                .is_ok_and(|m| m.file_type().is_symlink())
        {
            return Err("Refusing to write to a symlinked autostart path.".into());
        }
        let escaped = exe_str
            .replace('\\', "\\\\")
            .replace('"', "\\\"")
            .replace('$', "\\$")
            .replace('`', "\\`")
            .replace('%', "%%");
        let content = format!(
            "[Desktop Entry]\nType=Application\nName=PULSARBAR\nComment=AI usage limits and history monitor\nExec=\"{escaped}\"\nTerminal=false\nX-GNOME-Autostart-enabled=true\n"
        );
        atomic_write_private_text(&path, &content)?;
        Ok(())
    }
    #[cfg(target_os = "macos")]
    {
        let path = autostart_path()?;
        if !enabled {
            if let Ok(meta) = path.symlink_metadata() {
                if !meta.file_type().is_symlink() {
                    let _ = std::fs::remove_file(&path);
                }
            }
            return Ok(());
        }
        let dir = path.parent().ok_or("Invalid LaunchAgents directory.")?;
        std::fs::create_dir_all(dir).map_err(|_| "Could not create LaunchAgents directory.")?;
        if dir
            .symlink_metadata()
            .is_ok_and(|m| m.file_type().is_symlink())
            || path
                .symlink_metadata()
                .is_ok_and(|m| m.file_type().is_symlink())
        {
            return Err("Refusing to write to a symlinked LaunchAgent path.".into());
        }
        let xml_exe = exe_str
            .replace('&', "&amp;")
            .replace('<', "&lt;")
            .replace('>', "&gt;");
        let plist = format!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict>\n  <key>Label</key><string>com.taylor.aibar.desktop</string>\n  <key>ProgramArguments</key><array><string>{xml_exe}</string></array>\n  <key>RunAtLoad</key><true/>\n</dict>\n</plist>\n"
        );
        atomic_write_private_text(&path, &plist)?;
        Ok(())
    }
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        let reg = process::system_executable("reg")
            .map_err(|_| "Windows registry utility unavailable.".to_string())?;
        let status = if enabled {
            let quoted = format!("\"{exe_str}\"");
            std::process::Command::new(reg)
                .args([
                    "add",
                    "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run",
                    "/v",
                    "PULSARBAR",
                    "/t",
                    "REG_SZ",
                    "/d",
                    &quoted,
                    "/f",
                ])
                .creation_flags(0x0800_0000)
                .status()
        } else {
            std::process::Command::new(reg)
                .args([
                    "delete",
                    "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run",
                    "/v",
                    "PULSARBAR",
                    "/f",
                ])
                .creation_flags(0x0800_0000)
                .status()
        };
        if status.is_ok_and(|s| s.success()) || !enabled {
            Ok(())
        } else {
            Err("Could not update Windows startup entry.".into())
        }
    }
    #[cfg(not(any(target_os = "linux", target_os = "macos", target_os = "windows")))]
    {
        let _ = (enabled, exe_str);
        Err("Launch at login is not supported on this platform.".into())
    }
}

#[cfg(target_os = "linux")]
struct CachedPalette {
    path: PathBuf,
    modified: Option<std::time::SystemTime>,
    len: u64,
    value: Value,
}
#[cfg(target_os = "linux")]
static PALETTE_CACHE: LazyLock<std::sync::Mutex<Option<CachedPalette>>> =
    LazyLock::new(|| std::sync::Mutex::new(None));

#[tauri::command]
pub async fn omarchy_palette(window: WebviewWindow) -> Result<Value, String> {
    main_only(&window)?;
    tauri::async_runtime::spawn_blocking(read_palette)
        .await
        .map_err(|_| "Could not read Omarchy palette.".into())
}
fn read_palette() -> Value {
    #[cfg(target_os = "linux")]
    {
        let home = std::env::var_os("HOME")
            .map(std::path::PathBuf::from)
            .unwrap_or_default();
        let state = std::env::var_os("XDG_STATE_HOME")
            .map(std::path::PathBuf::from)
            .unwrap_or_else(|| home.join(".local/state"));
        let config = std::env::var_os("XDG_CONFIG_HOME")
            .map(std::path::PathBuf::from)
            .unwrap_or_else(|| home.join(".config"));
        for path in [
            state.join("omarchy/current/theme/colors.toml"),
            config.join("omarchy/current/theme/colors.toml"),
        ] {
            if let Ok(meta) = std::fs::metadata(&path) {
                let modified = meta.modified().ok();
                let len = meta.len();
                if let Ok(guard) = PALETTE_CACHE.lock() {
                    if let Some(ref cached) = *guard {
                        if cached.path == path && cached.modified == modified && cached.len == len {
                            return cached.value.clone();
                        }
                    }
                }
                if let Ok(bytes) = model::read_file(&path, 1024 * 1024) {
                    if let Ok(text) = std::str::from_utf8(&bytes) {
                        let parsed = parse_omarchy_palette(text);
                        if let Ok(mut guard) = PALETTE_CACHE.lock() {
                            *guard = Some(CachedPalette {
                                path,
                                modified,
                                len,
                                value: parsed.clone(),
                            });
                        }
                        return parsed;
                    }
                }
            }
        }
    }
    serde_json::json!({})
}

#[cfg(any(target_os = "linux", test))]
pub fn parse_omarchy_palette(text: &str) -> serde_json::Value {
    let mut colors = serde_json::Map::new();
    for line in text.lines() {
        if let Some((key, value)) = line.split_once('=') {
            let key = key.trim();
            let value = value.trim().trim_start_matches(['"', '\'']);
            let color = value.get(..7).unwrap_or("");
            if [
                "background",
                "foreground",
                "accent",
                "color8",
                "red",
                "blue",
            ]
            .contains(&key)
                && color.len() == 7
                && color.starts_with('#')
                && color[1..].bytes().all(|b| b.is_ascii_hexdigit())
            {
                colors.insert(key.to_owned(), serde_json::json!(color));
            }
        }
    }
    serde_json::Value::Object(colors)
}
