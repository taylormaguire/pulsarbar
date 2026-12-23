use chrono::{DateTime, Datelike, Duration, Local, Timelike, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    cell::RefCell,
    collections::{BTreeMap, HashMap, HashSet},
    fs,
    io::{BufWriter, Read, Write},
    path::{Path, PathBuf},
    time::SystemTime,
};

pub const PROVIDERS: [&str; 5] = ["claude", "codex", "gemini", "amp", "grok"];
pub fn provider_name(id: &str) -> &str {
    match id {
        "claude" => "Claude",
        "codex" => "ChatGPT / Codex",
        "gemini" => "Gemini / Antigravity",
        "amp" => "AMP Code",
        "grok" => "Grok",
        _ => "Unknown provider",
    }
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Account {
    pub id: String,
    pub provider: String,
    #[serde(default)]
    pub primary: bool,
    #[serde(default)]
    pub email: Option<String>,
    #[serde(default)]
    pub profile_path: Option<PathBuf>,
}
impl Account {
    pub fn valid(&self) -> bool {
        if !PROVIDERS.contains(&self.provider.as_str()) {
            return false;
        }
        if self.primary {
            return self.id == self.provider;
        }
        if self.id.is_empty()
            || self.id.len() >= 100
            || !self
                .id
                .bytes()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'-' | b'_'))
        {
            return false;
        }
        // Older secondary accounts can have short, non-UUID IDs. Keep them
        // unless they alias a primary, a Windows device, or a JS object key.
        let id = self.id.to_ascii_lowercase();
        !PROVIDERS.contains(&id.as_str())
            && !matches!(
                id.as_str(),
                "con"
                    | "prn"
                    | "aux"
                    | "nul"
                    | "__proto__"
                    | "prototype"
                    | "constructor"
                    | "tostring"
                    | "valueof"
                    | "hasownproperty"
                    | "isprototypeof"
                    | "propertyisenumerable"
                    | "tolocalestring"
                    | "__definegetter__"
                    | "__definesetter__"
                    | "__lookupgetter__"
                    | "__lookupsetter__"
            )
            && !matches!(
                id.as_bytes(),
                [b'c', b'o', b'm', b'1'..=b'9'] | [b'l', b'p', b't', b'1'..=b'9']
            )
    }
}
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Saved {
    pub version: u32,
    pub accounts: Vec<Account>,
    pub settings: Value,
}
impl Saved {
    fn valid_accounts(&self) -> bool {
        let mut ids = std::collections::HashSet::new();
        self.accounts
            .iter()
            .all(|a| a.valid() && ids.insert(a.id.to_ascii_lowercase()))
    }
}
impl Default for Saved {
    fn default() -> Self {
        Self {
            version: 1,
            accounts: PROVIDERS
                .iter()
                .map(|id| Account {
                    id: id.to_string(),
                    provider: id.to_string(),
                    primary: true,
                    email: None,
                    profile_path: None,
                })
                .collect(),
            settings: json!({"theme":"flat","layout":"onePage","showUsed":true,"showProviderDetails":true,"relativeDates":false,"showInsights":true,"insightsPlacement":"top","activeProviders":[],"interval":5,"ahead":10,"behind":15,"minimumElapsed":20,"badge":true,"alertsEnabled":false,"alertsWarnThreshold":85,"alertsNotifyOnReset":true,"alertsNotifyOnExpiring":true,"alertsQuietEnabled":false,"alertsQuietStart":22,"alertsQuietEnd":8,"snoozedUntil":{},"syncFolder":"","displayCurrency":"USD","monthlyBudgetUsd":null,"order":PROVIDERS,"plans":{},"monthlyCosts":{},"renewalDates":{},"reportedRenewalDates":{},"commands":{}}),
        }
    }
}
#[derive(Default)]
struct MetaCache {
    key: (u64, usize, usize),
    recorded_accounts: Vec<String>,
    earliest: Option<String>,
    overview_key: Option<(u64, usize, usize, usize, u64)>,
    overview_val: Option<Value>,
}

pub struct Data {
    pub root: PathBuf,
    pub saved: Saved,
    pub readings: Vec<Value>,
    pub samples: Vec<Value>,
    pub amp_reports: Vec<Value>,
    pub history_revision: u64,
    pub history_dirty: bool,
    pub error: Option<String>,
    writable: bool,
    meta_cache: RefCell<MetaCache>,
}
fn linked(meta: &fs::Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        meta.file_attributes() & 0x400 != 0 // FILE_ATTRIBUTE_REPARSE_POINT
    }
    #[cfg(not(windows))]
    meta.is_symlink()
}

pub fn private_directory(path: &Path) -> Result<(), String> {
    if !path.is_absolute()
        || path
            .components()
            .any(|part| part == std::path::Component::ParentDir)
    {
        return Err("Unsafe storage directory.".into());
    }
    if let Ok(meta) = path.symlink_metadata() {
        if linked(&meta) || !meta.is_dir() {
            return Err("Unsafe storage directory.".into());
        }
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        let mut cursor = PathBuf::new();
        for component in path.components() {
            cursor.push(component);
            if let Ok(meta) = cursor.symlink_metadata() {
                let root_os_link =
                    meta.is_symlink() && meta.uid() == 0 && cursor.parent() == Some(Path::new("/"));
                if !root_os_link && (meta.is_symlink() || !meta.is_dir()) {
                    return Err("Unsafe storage directory.".into());
                }
            }
        }
    }
    let mut builder = fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder
        .create(path)
        .map_err(|_| "Cannot create private storage.")?;
    #[cfg(unix)]
    {
        use std::{ffi::CString, os::unix::ffi::OsStrExt};
        let raw =
            CString::new(path.as_os_str().as_bytes()).map_err(|_| "Unsafe storage directory.")?;
        let fd = unsafe {
            libc::open(
                raw.as_ptr(),
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            )
        };
        if fd < 0 {
            return Err("Unsafe storage directory.".into());
        }
        struct FdGuard(libc::c_int);
        impl Drop for FdGuard {
            fn drop(&mut self) {
                unsafe {
                    libc::close(self.0);
                }
            }
        }
        let _fd = FdGuard(fd);
        let mut stat: libc::stat = unsafe { std::mem::zeroed() };
        if unsafe { libc::fstat(fd, &mut stat) } != 0 {
            return Err("Cannot check private storage.".into());
        }
        if (stat.st_mode & libc::S_IFMT) != libc::S_IFDIR {
            return Err("Unsafe storage directory.".into());
        }
        if stat.st_uid != unsafe { libc::geteuid() } {
            return Err("Unsafe storage directory owner.".into());
        }
        if (stat.st_mode & 0o777) != 0o700 && unsafe { libc::fchmod(fd, 0o700) } != 0 {
            return Err("Cannot secure private storage.".into());
        }
    }
    #[cfg(not(unix))]
    {
        let metadata = path
            .symlink_metadata()
            .map_err(|_| "Cannot check private storage.")?;
        if !metadata.is_dir() || linked(&metadata) {
            return Err("Unsafe storage directory.".into());
        }
        #[cfg(windows)]
        {
            pulsarbar_providers::process::ensure_private_dir(path)
                .map_err(|_| "Unsafe storage directory permissions.".to_string())?;
        }
    }
    Ok(())
}

// Missing is the only condition that permits fallback to an older file.
// A dangling link, access failure or other error must keep storage read-only.
fn present(path: &Path) -> bool {
    !matches!(path.symlink_metadata(), Err(e) if e.kind() == std::io::ErrorKind::NotFound)
}

pub fn read_file(path: &Path, limit: u64) -> Result<Vec<u8>, String> {
    let mut options = fs::OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_NOCTTY);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
        options.custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    // Verify the actual open handle. An earlier path check alone can race a
    // replacement with a link or FIFO between metadata() and open().
    let file = options.open(path).map_err(|_| "Cannot open saved data.")?;
    let meta = file.metadata().map_err(|_| "Cannot check saved data.")?;
    if linked(&meta) || !meta.is_file() || meta.len() > limit {
        return Err("Unsafe or oversized saved data.".into());
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if meta.nlink() != 1 || meta.uid() != unsafe { libc::geteuid() } {
            return Err("Unsafe saved data owner or link count.".into());
        }
    }
    let mut bytes = Vec::with_capacity((meta.len().min(limit)) as usize);
    file.take(limit.saturating_add(1))
        .read_to_end(&mut bytes)
        .map_err(|_| "Cannot read saved data.")?;
    if bytes.len() as u64 > limit {
        return Err("Oversized saved data.".into());
    }
    Ok(bytes)
}

pub fn atomic(path: &Path, value: &impl Serialize) -> Result<(), String> {
    private_directory(path.parent().ok_or("Invalid storage path")?)?;
    if let Ok(meta) = path.symlink_metadata() {
        if linked(&meta) || !meta.is_file() {
            return Err("Unsafe storage destination.".into());
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            if meta.nlink() != 1 || meta.uid() != unsafe { libc::geteuid() } {
                return Err("Unsafe storage destination owner or link count.".into());
            }
        }
    }
    let temp = path.with_extension(format!("{}.tmp", uuid::Uuid::new_v4()));
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(&temp)
        .map_err(|_| "Cannot create private temporary file.")?;
    let result = (|| {
        {
            let mut writer = BufWriter::with_capacity(64 * 1024, &mut file);
            serde_json::to_writer(&mut writer, value).map_err(|_| "Could not encode app data.")?;
            writer.flush().map_err(|_| "Could not save app data.")?;
        }
        file.sync_all().map_err(|_| "Could not save app data.")?;
        drop(file);
        // std::fs::rename requests REPLACE_EXISTING on Windows as well.
        #[cfg(windows)]
        {
            let mut last_err = None;
            for attempt in 0..4 {
                match fs::rename(&temp, path) {
                    Ok(()) => {
                        last_err = None;
                        break;
                    }
                    Err(err)
                        if err.kind() == std::io::ErrorKind::PermissionDenied && attempt < 3 =>
                    {
                        last_err = Some(err);
                        std::thread::sleep(std::time::Duration::from_millis(25 * (attempt + 1)));
                    }
                    Err(err) => {
                        last_err = Some(err);
                        break;
                    }
                }
            }
            if last_err.is_some() {
                return Err("Could not replace saved data.".to_string());
            }
            Ok(())
        }
        #[cfg(not(windows))]
        fs::rename(&temp, path).map_err(|_| "Could not replace saved data.".to_string())
    })();
    if result.is_err() {
        let _ = fs::remove_file(temp);
    }
    result
}
pub fn legacy_dir() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        dirs::data_dir().map(|p| p.join("AI Bar Desktop"))
    }
    #[cfg(not(target_os = "macos"))]
    {
        dirs::config_dir().map(|p| p.join("AI Bar Desktop"))
    }
}
impl Data {
    pub fn load(root: PathBuf) -> Self {
        Self::load_with_legacy(root, legacy_dir())
    }
    pub fn load_with_legacy(root: PathBuf, legacy: Option<PathBuf>) -> Self {
        let mut result = Self {
            root,
            saved: Saved::default(),
            readings: vec![],
            samples: vec![],
            amp_reports: vec![],
            history_revision: 1,
            history_dirty: false,
            error: None,
            writable: true,
            meta_cache: RefCell::new(MetaCache::default()),
        };
        if let Err(error) = private_directory(&result.root) {
            result.error = Some(error);
            result.writable = false;
            result.saved.accounts.clear();
            return result;
        }
        let current = result.root.join("accounts.json");
        let legacy = legacy.filter(|p| p != &result.root);
        let source = if present(&current) {
            Some(current.clone())
        } else {
            legacy
                .as_ref()
                .map(|p| p.join("accounts.json"))
                .filter(|p| present(p))
        };
        let safe_legacy_dir = legacy.as_ref().is_some_and(|p| {
            p.symlink_metadata()
                .is_ok_and(|m| m.is_dir() && !linked(&m))
                && p.join("profiles")
                    .symlink_metadata()
                    .is_ok_and(|m| m.is_dir() && !linked(&m))
        });
        if let Some(path) = source {
            match read_file(&path, 1024 * 1024).and_then(|bytes| {
                serde_json::from_slice::<Saved>(&bytes).map_err(|e| e.to_string())
            }) {
                Ok(mut saved) if saved.version == 1 && saved.settings.is_object() => {
                    if saved.accounts.len() > 256 || !saved.valid_accounts() {
                        result.writable = false;
                        result.error = Some(
                            "Account IDs are invalid or duplicated. The original file was preserved.".into(),
                        );
                    } else {
                        for a in &mut saved.accounts {
                            // Legacy folders can only belong to this account under the
                            // known Electron migration directory. Never trust a profile
                            // path from settings as an arbitrary filesystem destination.
                            let old = safe_legacy_dir
                                .then(|| legacy.as_ref().map(|p| p.join("profiles").join(&a.id)))
                                .flatten();
                            a.profile_path = old.filter(|old| {
                                !a.primary
                                    && ["codex", "gemini"].contains(&a.provider.as_str())
                                    && (path != current || a.profile_path.as_ref() == Some(old))
                                    && old
                                        .symlink_metadata()
                                        .is_ok_and(|m| m.is_dir() && !linked(&m))
                                    && private_directory(old).is_ok()
                            });
                        }
                        if !saved.accounts.iter().any(|a| a.provider == "grok") {
                            saved.accounts.push(Account {
                                id: "grok".into(),
                                provider: "grok".into(),
                                primary: true,
                                email: None,
                                profile_path: None,
                            });
                        }
                        result.saved = saved;
                    }
                }
                _ => {
                    result.writable = false;
                    result.error =
                        Some("Existing accounts could not be read and were preserved.".into());
                }
            }
        }
        let raw = std::mem::replace(&mut result.saved.settings, Saved::default().settings);
        result.apply_settings(&raw);
        for key in ["codex", "amp", "gemini"] {
            if let Some(path) = raw["commands"][key].as_str() {
                result.saved.settings["commands"][key] = json!(path);
            }
        }
        for account in &result.saved.accounts {
            if let Some(day) = raw["reportedRenewalDates"][&account.id]
                .as_str()
                .filter(|s| {
                    s.len() == 10 && chrono::NaiveDate::parse_from_str(s, "%Y-%m-%d").is_ok()
                })
            {
                result.saved.settings["reportedRenewalDates"][&account.id] = json!(day);
            }
        }
        let history_path = result.root.join("usage-history.json");
        let source = if present(&history_path) {
            Some(history_path)
        } else {
            legacy
                .map(|p| p.join("usage-history.json"))
                .filter(|p| present(p))
        };
        if let Some(path) = source {
            #[derive(Deserialize)]
            #[serde(rename_all = "camelCase")]
            struct HistoryArchive {
                version: u32,
                samples: Vec<Value>,
                #[serde(default)]
                amp_reports: Vec<Value>,
            }
            match read_file(&path, 128 * 1024 * 1024)
                .ok()
                .and_then(|bytes| serde_json::from_slice::<HistoryArchive>(&bytes).ok())
            {
                Some(archive)
                    if archive.version == 1
                        && archive.samples.len() <= 100_000
                        && archive.amp_reports.len() <= 10_000 =>
                {
                    result.samples = archive.samples;
                    result.amp_reports = archive.amp_reports;
                    let ids = result
                        .saved
                        .accounts
                        .iter()
                        .map(|a| a.id.as_str())
                        .collect::<std::collections::HashSet<_>>();
                    result.samples.retain(|s| {
                        s["id"].as_str().is_some_and(|id| ids.contains(id))
                            && millis(&s["fetchedAt"]).is_some()
                            && (s["resetCount"].is_null() || s["resetCount"].as_u64().is_some())
                            && s["windows"].as_array().is_some_and(|windows| {
                                windows.len() <= 64
                                    && windows.iter().all(|w| {
                                        w["used"]
                                            .as_f64()
                                            .is_some_and(|u| u.is_finite() && (0.0..=100.0).contains(&u))
                                            && (w["windowMs"].is_null()
                                                || w["windowMs"]
                                                    .as_i64()
                                                    .is_some_and(|ms| ms > 0))
                                    })
                            })
                    });
                    result.amp_reports.retain(|r| {
                        r["id"].as_str().is_some_and(|id| ids.contains(id))
                            && millis(&r["start"]).is_some()
                            && (r["cost"].is_null()
                                || r["cost"].as_f64().is_some_and(|c| c.is_finite() && c >= 0.0))
                            && (r["orbHours"].is_null()
                                || r["orbHours"]
                                    .as_f64()
                                    .is_some_and(|h| h.is_finite() && h >= 0.0))
                            && (r["tokens"].is_null() || r["tokens"].as_u64().is_some())
                    });
                }
                _ => {
                    result.writable = false;
                    result.error =
                        Some("Existing usage history could not be read and was preserved.".into());
                }
            }
        }
        result
    }
    pub fn save(&self) -> Result<(), String> {
        if !self.writable {
            return Err(self.error.clone().unwrap_or_default());
        }
        if !self.saved.valid_accounts() {
            return Err("Invalid or duplicate account IDs.".into());
        }
        atomic(&self.root.join("accounts.json"), &self.saved)
    }
    pub fn add_account(&mut self, account: Account) -> Result<(), String> {
        if self.saved.accounts.len() >= 256 {
            return Err("Maximum number of accounts reached.".into());
        }
        if !account.valid()
            || self
                .saved
                .accounts
                .iter()
                .any(|a| a.id.eq_ignore_ascii_case(&account.id))
        {
            return Err("Invalid account ID.".into());
        }
        self.saved.accounts.push(account);
        if let Err(error) = self.save() {
            self.saved.accounts.pop();
            return Err(error);
        }
        Ok(())
    }
    pub fn remove_account(&mut self, id: &str) -> Result<(), String> {
        let Some(index) = self
            .saved
            .accounts
            .iter()
            .position(|a| a.id == id && !a.primary)
        else {
            return Ok(());
        };
        let removed = self.saved.accounts.remove(index);
        if let Err(error) = self.save() {
            self.saved.accounts.insert(index, removed);
            return Err(error);
        }
        self.readings.retain(|r| r["id"] != id);
        Ok(())
    }
    #[cfg(test)]
    pub fn save_history(&self) -> Result<(), String> {
        let (path, payload) = self.history_payload()?;
        atomic(&path, &payload)
    }
    pub fn history_payload(&self) -> Result<(PathBuf, Value), String> {
        if !self.writable {
            return Err(self.error.clone().unwrap_or_default());
        }
        Ok((
            self.root.join("usage-history.json"),
            json!({"version":1,"samples":self.samples,"ampReports":self.amp_reports}),
        ))
    }
    fn ensure_meta_cache(&self) {
        let key = (
            self.history_revision,
            self.samples.len(),
            self.amp_reports.len(),
        );
        let mut cache = self.meta_cache.borrow_mut();
        if cache.key == key && (key.1 > 0 || key.2 > 0 || cache.recorded_accounts.is_empty()) {
            // Re-verify only if key changed (initial key is (0,0,0) while revision starts at 1).
            return;
        }
        let mut ids: HashSet<&str> = HashSet::new();
        let mut earliest_pair: Option<(i64, String)> = None;
        for s in &self.samples {
            if let Some(id) = s["id"].as_str() {
                ids.insert(id);
            }
            if let Some(ms) = millis(&s["fetchedAt"]) {
                if let Some(raw) = s["fetchedAt"].as_str() {
                    if earliest_pair.as_ref().is_none_or(|(cur, _)| ms < *cur) {
                        earliest_pair = Some((ms, raw.to_string()));
                    }
                }
            }
        }
        for r in &self.amp_reports {
            if let Some(id) = r["id"].as_str() {
                ids.insert(id);
            }
            if let Some(ms) = millis(&r["start"]) {
                if let Some(raw) = r["start"].as_str() {
                    if earliest_pair.as_ref().is_none_or(|(cur, _)| ms < *cur) {
                        earliest_pair = Some((ms, raw.to_string()));
                    }
                }
            }
        }
        let mut out: Vec<String> = ids.into_iter().map(str::to_string).collect();
        out.sort();
        cache.key = key;
        cache.recorded_accounts = out;
        cache.earliest = earliest_pair.map(|(_, s)| s);
        cache.overview_key = None;
        cache.overview_val = None;
    }
    pub fn recorded_accounts(&self) -> Vec<String> {
        self.ensure_meta_cache();
        self.meta_cache.borrow().recorded_accounts.clone()
    }
    pub fn history_meta(&self) -> Value {
        self.ensure_meta_cache();
        let earliest = self.meta_cache.borrow().earliest.clone();
        let bytes = fs::metadata(self.root.join("usage-history.json"))
            .ok()
            .map(|m| m.len());
        json!({
            "samples": self.samples.len(),
            "ampReports": self.amp_reports.len(),
            "earliest": earliest,
            "bytes": bytes,
            "revision": self.history_revision,
        })
    }
    pub fn profile(&self, account: &Account) -> Result<PathBuf, String> {
        if !account.valid() {
            return Err("Invalid provider account.".into());
        }
        let profile = account
            .profile_path
            .clone()
            .unwrap_or_else(|| self.root.join("profiles").join(&account.id));
        let profiles = profile.parent().ok_or("Invalid profile location.")?;
        let root = profiles.parent().ok_or("Invalid profile location.")?;
        if root != self.root && Some(root) != legacy_dir().as_deref() {
            return Err("Untrusted provider profile.".into());
        }
        if profile != root.join("profiles").join(&account.id) {
            return Err("Profile belongs to a different account.".into());
        }
        private_directory(root)?;
        private_directory(profiles)?;
        private_directory(&profile)?;
        Ok(profile)
    }
    pub fn set_reading(&mut self, account: &Account, value: Result<Value, String>) {
        let mut reading = self
            .readings
            .iter()
            .find(|r| r["id"] == account.id)
            .cloned()
            .unwrap_or_else(|| json!({"windows":[],"credits":[],"resets":[]}));
        match value {
            Ok(value)
                if !account.primary
                    && account.email.is_some()
                    && value["email"]
                        .as_str()
                        .is_none_or(|actual| actual.is_empty()) =>
            {
                // The first poll can arrive before Claude's identity lookup finishes.
                // Do not attach a reading or a billing date to an unverified profile.
                reading = json!({"windows":[],"credits":[],"resets":[],"error":"Waiting for the provider to confirm the account email. If this continues, reconnect this account."});
            }
            Ok(value) => {
                if let Some(obj) = value.as_object() {
                    for (key, value) in obj {
                        reading[key] = value.clone();
                    }
                }
                reading["error"] = Value::Null;
                if let (Some(expected), Some(actual)) = (&account.email, reading["email"].as_str())
                {
                    if !account.primary && !actual.eq_ignore_ascii_case(expected) {
                        reading = json!({"windows":[],"credits":[],"resets":[],"error":"Connected account does not match the configured email. Reconnect this account."});
                    }
                }
            }
            Err(message) => reading["error"] = json!(message),
        }
        reading["id"] = json!(account.id);
        reading["provider"] = json!(account.provider);
        reading["name"] = json!(provider_name(&account.provider));
        if reading["email"].is_null() {
            reading["email"] = json!(account.email);
        }
        if reading["error"].is_null()
            && reading["fetchedAt"].is_string()
            && record_sample(&mut self.samples, &reading)
        {
            self.history_revision = self.history_revision.wrapping_add(1);
            self.history_dirty = true;
        }
        self.readings.retain(|r| r["id"] != account.id);
        self.readings.push(reading);
    }
    pub fn record_renewal(&mut self, id: &str, value: &str) -> Result<bool, String> {
        if !self
            .saved
            .accounts
            .iter()
            .any(|a| a.id == id && ["claude", "grok"].contains(&a.provider.as_str()))
        {
            return Ok(false);
        }
        let Some(date) = chrono::NaiveDate::parse_from_str(value, "%Y-%m-%d")
            .ok()
            .filter(|d| value.len() == 10 && *d >= Local::now().date_naive())
        else {
            return Ok(false);
        };
        let value = json!(date.to_string());
        if self.saved.settings["reportedRenewalDates"][id] == value {
            return Ok(false);
        }
        if !self.saved.settings["reportedRenewalDates"].is_object() {
            self.saved.settings["reportedRenewalDates"] = json!({});
        }
        let previous = self.saved.settings["reportedRenewalDates"].clone();
        self.saved.settings["reportedRenewalDates"][id] = value;
        if let Err(error) = self.save() {
            self.saved.settings["reportedRenewalDates"] = previous;
            return Err(error);
        }
        Ok(true)
    }
    pub fn update_settings(&mut self, value: Value) -> Result<(), String> {
        let previous = self.saved.settings.clone();
        self.apply_settings(&value);
        if let Err(error) = self.save() {
            self.saved.settings = previous;
            return Err(error);
        }
        Ok(())
    }
    fn apply_settings(&mut self, value: &Value) {
        for (key, choices) in [
            (
                "theme",
                vec![
                    "flat",
                    "omarchy",
                    "omarchyProviderColors",
                    "glass",
                    "providerColors",
                    "providerColorsGlass",
                    "pulsar",
                    "pulsarProviderColors",
                ],
            ),
            ("layout", vec!["onePage", "tabs"]),
            ("insightsPlacement", vec!["top", "bottom"]),
        ] {
            if let Some(v) = value[key].as_str() {
                if choices.contains(&v) {
                    self.saved.settings[key] = json!(v);
                }
            }
        }
        for key in [
            "showUsed",
            "badge",
            "showInsights",
            "showProviderDetails",
            "relativeDates",
            "alertsEnabled",
            "alertsNotifyOnReset",
            "alertsNotifyOnExpiring",
            "alertsQuietEnabled",
        ] {
            if value[key].is_boolean() {
                self.saved.settings[key] = value[key].clone();
            }
        }
        if let Some(threshold) = value["alertsWarnThreshold"]
            .as_f64()
            .filter(|n| n.is_finite())
        {
            self.saved.settings["alertsWarnThreshold"] =
                json!(threshold.round().clamp(50., 95.) as u64);
        }
        for key in ["alertsQuietStart", "alertsQuietEnd"] {
            if let Some(h) = value[key].as_f64().filter(|n| n.is_finite()) {
                self.saved.settings[key] = json!(h.round().clamp(0., 23.) as u64);
            }
        }
        if let Some(cur) = value["displayCurrency"].as_str() {
            if ["USD", "EUR", "GBP", "CAD", "AUD", "JPY"].contains(&cur) {
                self.saved.settings["displayCurrency"] = json!(cur);
            }
        }
        if value.get("monthlyBudgetUsd").is_some() {
            if value["monthlyBudgetUsd"].is_null() {
                self.saved.settings["monthlyBudgetUsd"] = Value::Null;
            } else if let Some(b) = value["monthlyBudgetUsd"]
                .as_f64()
                .filter(|n| n.is_finite() && *n > 0.0 && *n <= 100_000.0)
            {
                self.saved.settings["monthlyBudgetUsd"] = json!((b * 100.0).round() / 100.0);
            }
        }
        for key in ["interval", "ahead", "behind", "minimumElapsed"] {
            if let Some(number) = value[key].as_f64().filter(|n| n.is_finite()) {
                self.saved.settings[key] = json!(number
                    .round()
                    .clamp(1., if key == "interval" { 30. } else { 100. })
                    as u64);
            }
        }
        if value["order"].is_array() {
            self.saved.settings["order"] = normalize_order(&value["order"]);
        }
        if let Some(values) = value["activeProviders"].as_array() {
            let mut ids = Vec::new();
            for id in values
                .iter()
                .filter_map(Value::as_str)
                .filter(|id| PROVIDERS.contains(id))
            {
                if !ids.contains(&id) {
                    ids.push(id);
                }
            }
            self.saved.settings["activeProviders"] = json!(ids);
        }
        if value["renewalDates"].is_object() {
            let mut dates = json!({});
            for account in &self.saved.accounts {
                if let Some(date) = value["renewalDates"][&account.id].as_str() {
                    if chrono::NaiveDate::parse_from_str(date, "%Y-%m-%d").is_ok()
                        && date.len() == 10
                    {
                        dates[&account.id] = json!(date);
                    }
                }
            }
            self.saved.settings["renewalDates"] = dates;
        }
        if value["plans"].is_object() {
            let mut plans = json!({});
            for account in &self.saved.accounts {
                if let Some(label) = value["plans"][&account.id].as_str() {
                    plans[&account.id] = json!(label.trim().chars().take(60).collect::<String>());
                }
            }
            self.saved.settings["plans"] = plans;
        }
        if value["monthlyCosts"].is_object() {
            let mut costs = json!({});
            for account in &self.saved.accounts {
                if let Some(amount) = value["monthlyCosts"][&account.id]
                    .as_f64()
                    .filter(|n| n.is_finite() && *n > 0.0 && *n <= 100_000.0)
                {
                    costs[&account.id] = json!((amount * 100.0).round() / 100.0);
                }
            }
            self.saved.settings["monthlyCosts"] = costs;
        }
    }
}
pub fn normalize_order(value: &Value) -> Value {
    let mut order: Vec<String> = vec![];
    for id in value
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .chain(PROVIDERS)
    {
        if PROVIDERS.contains(&id) && !order.iter().any(|s| s == id) {
            order.push(id.to_string());
        }
    }
    json!(order)
}
pub fn millis(value: &Value) -> Option<i64> {
    value
        .as_str()
        .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
        .map(|d| d.timestamp_millis())
}
pub fn record_sample(samples: &mut Vec<Value>, reading: &Value) -> bool {
    let Some(time) = millis(&reading["fetchedAt"]) else {
        return false;
    };
    if let Some(index) = samples.iter().rposition(|s| s["id"] == reading["id"]) {
        let old = &samples[index];
        if old["fetchedAt"] == reading["fetchedAt"] {
            return false;
        }
        let old_windows = old["windows"].as_array();
        let new_windows = reading["windows"].as_array();
        let resets_changed = |prior: &Value, current: &Value| match (millis(prior), millis(current)) {
            (Some(a), Some(b)) => (a - b).abs() > 300_000,
            (None, None) => prior != current,
            _ => true,
        };
        let dropped = new_windows.into_iter().flatten().any(|w| {
            let prior = old_windows
                .into_iter()
                .flatten()
                .find(|p| p["id"] == w["id"]);
            prior
                .map(|p| {
                    resets_changed(&p["resetsAt"], &w["resetsAt"])
                        || w["used"].as_f64().unwrap_or(0.) < p["used"].as_f64().unwrap_or(0.)
                })
                .unwrap_or(true)
        }) || old_windows.into_iter().flatten().any(|p| {
            !new_windows
                .into_iter()
                .flatten()
                .any(|w| w["id"] == p["id"])
        });
        if millis(&old["fetchedAt"]).map(|d| d / 900_000) == Some(time / 900_000) && !dropped {
            samples.remove(index);
        }
    }
    let resets: Vec<_> = reading["resets"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|r| json!({"title":r["title"].as_str(), "expiresAt": r["expiresAt"].as_str()}))
        .collect();
    samples.push(json!({"id":reading["id"],"provider":reading["provider"],"fetchedAt":reading["fetchedAt"],"windows":reading["windows"],"credits":reading["credits"],"plan":reading["plan"].as_str(),"resetCount":reading["resetCount"].as_u64(),"resets":resets}));
    let cutoff = time - 26 * 604_800_000;
    if samples
        .first()
        .and_then(|s| millis(&s["fetchedAt"]))
        .is_none_or(|first| first < cutoff)
    {
        samples.retain(|s| {
            millis(&s["fetchedAt"])
                .map(|d| d >= cutoff)
                .unwrap_or(false)
        });
    }
    true
}
pub fn badge_count(readings: &[Value], settings: &Value) -> usize {
    if settings["badge"] == false {
        return 0;
    }
    let now = Utc::now().timestamp_millis();
    readings
        .iter()
        .filter(|r| {
            r["error"].is_null()
                && millis(&r["fetchedAt"])
                    .map(|t| now - t <= 3_600_000)
                    .unwrap_or(false)
        })
        .map(|r| {
            let windows = r["windows"]
                .as_array()
                .into_iter()
                .flatten()
                .filter(|w| {
                    let (Some(end), Some(length), Some(used)) = (
                        millis(&w["resetsAt"]),
                        w["windowMs"].as_f64(),
                        w["used"].as_f64(),
                    ) else {
                        return false;
                    };
                    let elapsed = now as f64 - (end as f64 - length);
                    if length <= 0. || elapsed <= 0. || end <= now || elapsed >= length {
                        return false;
                    }
                    let expected = elapsed / length * 100.;
                    let delta = (used - expected).round();
                    used >= 100.
                        || (delta >= settings["ahead"].as_f64().unwrap_or(10.)
                            && used > 0.
                            && now as f64 + (100. - used) / used * elapsed < end as f64)
                        || (delta <= -settings["behind"].as_f64().unwrap_or(15.)
                            && expected >= settings["minimumElapsed"].as_f64().unwrap_or(20.))
                })
                .count();
            windows
                + r["resets"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter(|reset| {
                        millis(&reset["expiresAt"])
                            .map(|end| end > now && end - now <= 604_800_000)
                            .unwrap_or(false)
                    })
                    .count()
        })
        .sum()
}
pub fn weeks_count(count: usize) -> Vec<(DateTime<Utc>, DateTime<Utc>)> {
    use chrono::{Datelike, TimeZone};
    let clamped = count.clamp(1, 26) as i64;
    let resolve_local = |naive: chrono::NaiveDateTime| {
        Local
            .from_local_datetime(&naive)
            .earliest()
            .or_else(|| {
                naive
                    .checked_add_signed(Duration::hours(1))
                    .and_then(|shifted| Local.from_local_datetime(&shifted).earliest())
            })
    };
    let today = Local::now().date_naive();
    let monday = today - Duration::days(today.weekday().num_days_from_monday() as i64);
    (0..clamped)
        .filter_map(|i| {
            let start = resolve_local((monday - Duration::weeks(i)).and_hms_opt(0, 0, 0)?)?;
            let end = resolve_local(
                (monday - Duration::weeks(i) + Duration::weeks(1)).and_hms_opt(0, 0, 0)?,
            )?;
            Some((start.with_timezone(&Utc), end.with_timezone(&Utc)))
        })
        .collect()
}

fn format_usd(v: f64) -> String {
    format!("${v:.2}")
}

fn csv_escape(s: &str) -> String {
    // Neutralize spreadsheet formula prefixes (=, +, -, @, tab, CR) to prevent CSV/DDE injection.
    let safe: std::borrow::Cow<'_, str> = if s.starts_with(['=', '+', '-', '@', '\t', '\r']) {
        std::borrow::Cow::Owned(format!("'{s}"))
    } else {
        std::borrow::Cow::Borrowed(s)
    };
    if safe.contains([',', '"', '\n', '\r']) {
        format!("\"{}\"", safe.replace('"', "\"\""))
    } else {
        safe.into_owned()
    }
}

fn overview_settings_digest(data: &Data) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    data.saved.accounts.len().hash(&mut h);
    for a in &data.saved.accounts {
        a.id.hash(&mut h);
        a.email.hash(&mut h);
    }
    data.saved.settings["order"].to_string().hash(&mut h);
    data.saved.settings["monthlyCosts"].to_string().hash(&mut h);
    Local::now().date_naive().hash(&mut h);
    h.finish()
}

impl Data {
    pub fn archive_windows(&self, account_id: &str) -> Vec<(String, String)> {
        let mut names: BTreeMap<String, String> = BTreeMap::new();
        for s in &self.samples {
            if s["id"].as_str() != Some(account_id) {
                continue;
            }
            if let Some(windows) = s["windows"].as_array() {
                for w in windows {
                    if let (Some(id), Some(title)) = (w["id"].as_str(), w["title"].as_str()) {
                        names.insert(id.to_string(), title.to_string());
                    }
                }
            }
        }
        if let Some(r) = self.readings.iter().find(|r| r["id"].as_str() == Some(account_id)) {
            if let Some(windows) = r["windows"].as_array() {
                for w in windows {
                    if let (Some(id), Some(title)) = (w["id"].as_str(), w["title"].as_str()) {
                        names.entry(id.to_string()).or_insert_with(|| title.to_string());
                    }
                }
            }
        }
        let mut list: Vec<(String, String)> = names.into_iter().collect();
        list.sort_by(|a, b| {
            let aw = a.1.to_ascii_lowercase().contains("weekly");
            let bw = b.1.to_ascii_lowercase().contains("weekly");
            bw.cmp(&aw).then_with(|| a.1.cmp(&b.1))
        });
        list
    }

    pub fn history_overview(&self, count: usize) -> Value {
        let count = count.clamp(1, 26);
        self.ensure_meta_cache();
        let okey = (
            self.history_revision,
            self.samples.len(),
            self.amp_reports.len(),
            count,
            overview_settings_digest(self),
        );
        if let Some(cached) = {
            let c = self.meta_cache.borrow();
            if c.overview_key == Some(okey) {
                c.overview_val.clone()
            } else {
                None
            }
        } {
            return cached;
        }
        let desc = weeks_count(count);
        let asc: Vec<_> = desc.iter().copied().rev().collect();
        let current_start_ms = desc.first().map(|(s, _)| s.timestamp_millis());
        let order_val = normalize_order(&self.saved.settings["order"]);
        let order: Vec<&str> = order_val
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .collect();

        let mut rows = Vec::new();
        let mut tracked_series = 0usize;
        let mut total_amp_spend = 0.0f64;
        let mut amp_report_count = 0usize;
        let mut subscription_monthly = 0.0f64;

        for provider_id in order {
            let matching: Vec<&Account> = self
                .saved
                .accounts
                .iter()
                .filter(|a| a.provider == provider_id)
                .collect();
            for account in matching {
                let monthly_cost = self.saved.settings["monthlyCosts"][&account.id]
                    .as_f64()
                    .filter(|n| n.is_finite() && *n > 0.0 && *n <= 100_000.0);
                if let Some(c) = monthly_cost {
                    subscription_monthly += c;
                }
                let email = self
                    .readings
                    .iter()
                    .find(|r| r["id"] == account.id)
                    .and_then(|r| r["email"].as_str())
                    .or(account.email.as_deref())
                    .unwrap_or(if account.primary {
                        "Primary account"
                    } else {
                        "Additional account"
                    });

                if account.provider == "amp" {
                    let mut by_start: HashMap<i64, &Value> = HashMap::new();
                    for r in &self.amp_reports {
                        if r["id"].as_str() == Some(account.id.as_str()) {
                            if let Some(ms) = millis(&r["start"]) {
                                by_start.insert(ms, r);
                            }
                        }
                    }
                    let mut costs = Vec::new();
                    for (s, _) in &desc {
                        if let Some(c) = by_start
                            .get(&s.timestamp_millis())
                            .and_then(|r| r["cost"].as_f64())
                            .filter(|c| c.is_finite() && *c >= 0.0)
                        {
                            costs.push(c);
                        }
                    }
                    if costs.is_empty() && !account.primary {
                        continue;
                    }
                    let max_cost = costs.iter().copied().fold(1.0f64, f64::max);
                    let recorded_weeks = costs.len();
                    if recorded_weeks > 0 {
                        tracked_series += 1;
                    }
                    total_amp_spend += costs.iter().sum::<f64>();
                    amp_report_count += recorded_weeks;

                    let cells: Vec<Value> = asc
                        .iter()
                        .map(|(s, e)| {
                            let ms = s.timestamp_millis();
                            let rep = by_start.get(&ms).copied();
                            let cost = rep
                                .and_then(|r| r["cost"].as_f64())
                                .filter(|c| c.is_finite() && *c >= 0.0);
                            let partial = Some(ms) == current_start_ms
                                || rep
                                    .and_then(|r| millis(&r["end"]))
                                    .is_some_and(|em| em < e.timestamp_millis());
                            json!({
                                "start": s.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
                                "intensity": cost.map(|c| (c / max_cost).clamp(0.08, 1.0)),
                                "value": cost,
                                "displayValue": cost.map(format_usd).unwrap_or_else(|| "Not recorded".into()),
                                "sampleCount": usize::from(rep.is_some()),
                                "isPartial": partial,
                            })
                        })
                        .collect();
                    let wow = if desc.len() > 2 {
                        let last = by_start
                            .get(&desc[1].0.timestamp_millis())
                            .filter(|r| {
                                millis(&r["end"])
                                    .is_some_and(|em| em >= desc[1].1.timestamp_millis())
                            })
                            .and_then(|r| r["cost"].as_f64());
                        let prev = by_start
                            .get(&desc[2].0.timestamp_millis())
                            .filter(|r| {
                                millis(&r["end"])
                                    .is_some_and(|em| em >= desc[2].1.timestamp_millis())
                            })
                            .and_then(|r| r["cost"].as_f64());
                        last.zip(prev).map(|(l, p)| {
                            let d = l - p;
                            format!("{}{} WoW", if d >= 0.0 { "+" } else { "−" }, format_usd(d.abs()))
                        })
                    } else {
                        None
                    };
                    let peak_label = if costs.is_empty() {
                        "—".to_string()
                    } else {
                        format_usd(costs.iter().copied().fold(0.0f64, f64::max))
                    };
                    let avg_label = if costs.is_empty() {
                        None
                    } else {
                        Some(format!("{}/wk", format_usd(costs.iter().sum::<f64>() / costs.len() as f64)))
                    };
                    rows.push(json!({
                        "accountId": account.id,
                        "provider": account.provider,
                        "providerName": provider_name(&account.provider),
                        "accountLabel": email,
                        "metricTitle": "Recorded cost",
                        "peakLabel": peak_label,
                        "averageLabel": avg_label,
                        "wowLabel": wow,
                        "monthlyCost": monthly_cost,
                        "recordedWeeks": recorded_weeks,
                        "cells": cells,
                    }));
                } else {
                    let windows = self.archive_windows(&account.id);
                    let chosen = windows.first();
                    let detail = chosen.map(|(wid, _)| {
                        self.observed_week_buckets(&account.id, wid, &desc)
                    });
                    let mut by_start: HashMap<i64, (f64, usize)> = HashMap::new();
                    if let Some(ref buckets) = detail {
                        for b in buckets {
                            by_start.insert(b.start_ms, (b.peak, b.count));
                        }
                    }
                    if by_start.is_empty() && !account.primary {
                        continue;
                    }
                    if !by_start.is_empty() {
                        tracked_series += 1;
                    }
                    let peaks: Vec<f64> = by_start.values().map(|(p, _)| *p).collect();
                    let peak_label = peaks
                        .iter()
                        .copied()
                        .reduce(f64::max)
                        .map(|p| format!("{}%", p.round() as i64))
                        .unwrap_or_else(|| "—".to_string());
                    let avg_label = (!peaks.is_empty()).then(|| {
                        let avg = peaks.iter().sum::<f64>() / peaks.len() as f64;
                        format!("avg {}%", avg.round() as i64)
                    });
                    let wow = if desc.len() > 2 {
                        let last = by_start.get(&desc[1].0.timestamp_millis()).map(|(p, _)| *p);
                        let prev = by_start.get(&desc[2].0.timestamp_millis()).map(|(p, _)| *p);
                        last.zip(prev).map(|(l, p)| {
                            let d = (l - p).round() as i64;
                            format!("{}{} pts WoW", if d >= 0 { "+" } else { "−" }, d.abs())
                        })
                    } else {
                        None
                    };
                    let cells: Vec<Value> = asc
                        .iter()
                        .map(|(s, _)| {
                            let ms = s.timestamp_millis();
                            let hit = by_start.get(&ms).copied();
                            json!({
                                "start": s.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
                                "intensity": hit.map(|(p, _)| (p / 100.0).clamp(0.06, 1.0)),
                                "value": hit.map(|(p, _)| p),
                                "displayValue": hit.map(|(p, _)| format!("{}%", p.round() as i64)).unwrap_or_else(|| "Not recorded".into()),
                                "sampleCount": hit.map(|(_, c)| c).unwrap_or(0),
                                "isPartial": Some(ms) == current_start_ms,
                            })
                        })
                        .collect();
                    rows.push(json!({
                        "accountId": account.id,
                        "provider": account.provider,
                        "providerName": provider_name(&account.provider),
                        "accountLabel": email,
                        "metricTitle": chosen.map(|(_, t)| t.as_str()).unwrap_or("Weekly peak"),
                        "peakLabel": peak_label,
                        "averageLabel": avg_label,
                        "wowLabel": wow,
                        "monthlyCost": monthly_cost,
                        "recordedWeeks": by_start.len(),
                        "cells": cells,
                    }));
                }
            }
        }

        let week_starts: Vec<String> = asc
            .iter()
            .map(|(s, _)| s.to_rfc3339_opts(chrono::SecondsFormat::Millis, true))
            .collect();
        let amp_monthly_run_rate = if amp_report_count > 0 {
            (total_amp_spend / amp_report_count as f64) * 4.33
        } else {
            0.0
        };
        let estimated_monthly_spend = if subscription_monthly > 0.0 {
            Some(((subscription_monthly + amp_monthly_run_rate) * 100.0).round() / 100.0)
        } else {
            None
        };
        let result = json!({
            "rangeWeeks": count,
            "weeks": week_starts,
            "rows": rows,
            "rightSizing": self.right_sizing_signals(count),
            "burnRhythm": self.burn_rhythm(count),
            "summary": {
                "samples": self.samples.len(),
                "trackedSeries": tracked_series,
                "totalSeries": rows.len(),
                "ampSpend": if amp_report_count > 0 { Some(total_amp_spend) } else { None },
                "ampReports": amp_report_count,
                "subscriptionMonthly": if subscription_monthly > 0.0 { Some(subscription_monthly) } else { None },
                "ampMonthlyRunRate": if amp_report_count > 0 { Some((amp_monthly_run_rate * 100.0).round() / 100.0) } else { None },
                "estimatedMonthlySpend": estimated_monthly_spend,
            },
            "meta": self.history_meta(),
        });
        {
            let mut c = self.meta_cache.borrow_mut();
            c.overview_key = Some(okey);
            c.overview_val = Some(result.clone());
        }
        result
    }

    pub fn right_sizing_signals(&self, count: usize) -> Vec<Value> {
        let count = count.clamp(1, 26);
        let desc = weeks_count(count);
        let order: Vec<String> = normalize_order(&self.saved.settings["order"])
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(Value::as_str)
            .map(str::to_string)
            .collect();
        let mut out: Vec<(u8, f64, Value)> = Vec::new();
        for provider_id in order {
            if provider_id == "amp" {
                continue;
            }
            for account in self
                .saved
                .accounts
                .iter()
                .filter(|a| a.provider == provider_id)
            {
                let windows = self.archive_windows(&account.id);
                let Some((wid, _)) = windows.first() else {
                    continue;
                };
                let buckets = self.observed_week_buckets(&account.id, wid, &desc);
                if buckets.len() < 3 {
                    continue;
                }
                let recorded = buckets.len();
                let avg = buckets.iter().map(|b| b.peak).sum::<f64>() / recorded as f64;
                let high = buckets.iter().filter(|b| b.peak >= 90.0).count();
                let limit_hits = buckets.iter().filter(|b| b.peak >= 100.0).count();
                let monthly_cost = self.saved.settings["monthlyCosts"][&account.id]
                    .as_f64()
                    .filter(|n| n.is_finite() && *n > 0.0 && *n <= 100_000.0);
                let cost_per_cycle = monthly_cost.and_then(|c| {
                    if avg > 1.0 {
                        Some((((c / 4.333) / (avg / 100.0)) * 100.0).round() / 100.0)
                    } else {
                        None
                    }
                });
                let high_share = high as f64 / recorded as f64;
                let (rank, kind, headline, detail) =
                    if limit_hits >= 2 || (high_share >= 0.5 && recorded >= 4) {
                        (
                            0u8,
                            "bottlenecked",
                            "Frequently bottlenecked",
                            format!(
                                "Hit 90%+ in {high} of {recorded} weeks (avg {}%, {limit_hits} capped)",
                                avg.round() as i64
                            ),
                        )
                    } else if recorded >= 4 && avg < 35.0 && monthly_cost.unwrap_or(0.0) >= 20.0 {
                        let cost_text = monthly_cost
                            .map(|c| format!(" on ${c:.0}/mo"))
                            .unwrap_or_default();
                        (
                            1u8,
                            "overProvisioned",
                            "Likely over-provisioned",
                            format!(
                                "Averaged {}% weekly peak across {recorded} weeks{cost_text}",
                                avg.round() as i64
                            ),
                        )
                    } else if recorded >= 4 {
                        let cost_note = cost_per_cycle
                            .map(|c| format!(" · ~${c:.0}/full week"))
                            .unwrap_or_default();
                        (
                            2u8,
                            "balanced",
                            "Well-sized plan",
                            format!(
                                "Avg {}% peak across {recorded} weeks{cost_note}",
                                avg.round() as i64
                            ),
                        )
                    } else {
                        continue;
                    };
                out.push((
                    rank,
                    avg,
                    json!({
                        "accountId": account.id,
                        "provider": account.provider,
                        "providerName": provider_name(&account.provider),
                        "kind": kind,
                        "headline": headline,
                        "detail": detail,
                        "avgPeakPercent": (avg * 10.0).round() / 10.0,
                        "limitHitWeeks": limit_hits,
                        "recordedWeeks": recorded,
                        "monthlyCost": monthly_cost,
                        "costPerFullCycle": cost_per_cycle,
                    }),
                ));
            }
        }
        out.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| b.1.total_cmp(&a.1)));
        out.into_iter().map(|(_, _, v)| v).collect()
    }

    pub fn burn_rhythm(&self, count: usize) -> Value {
        let count = count.clamp(1, 26);
        let desc = weeks_count(count);
        let Some((earliest, _)) = desc.last() else {
            return Value::Null;
        };
        let Some((_, latest)) = desc.first() else {
            return Value::Null;
        };
        let earliest_ms = earliest.timestamp_millis();
        let latest_ms = latest.timestamp_millis();

        let mut rows: Vec<(i64, &Value)> = self
            .samples
            .iter()
            .filter_map(|s| {
                let ts = s["fetchedAt"]
                    .as_str()
                    .and_then(|t| DateTime::parse_from_rfc3339(t).ok())
                    .map(|d| d.timestamp_millis())?;
                (ts >= earliest_ms && ts < latest_ms).then_some((ts, s))
            })
            .collect();
        rows.sort_by_key(|(ts, _)| *ts);

        let mut last_by_series: HashMap<String, (i64, f64)> = HashMap::new();
        let mut weekday_totals = [0.0f64; 7];
        let mut block_totals = [0.0f64; 4];
        let mut intervals = 0usize;

        for (ts_ms, sample) in rows {
            let prov = sample["provider"].as_str().unwrap_or("");
            let acct = sample["id"]
                .as_str()
                .or_else(|| sample["accountId"].as_str())
                .unwrap_or(prov);
            let Some(windows) = sample["windows"].as_array() else {
                continue;
            };
            let local_dt = DateTime::from_timestamp_millis(ts_ms)
                .map(|u| u.with_timezone(&Local));
            let Some(local_dt) = local_dt else { continue };
            for w in windows {
                let Some(wid) = w["id"].as_str() else { continue };
                let Some(used) = w["used"]
                    .as_f64()
                    .or_else(|| w["usedPercent"].as_f64())
                    .filter(|n| n.is_finite())
                else {
                    continue;
                };
                let key = format!("{prov}|{acct}|{wid}");
                if let Some((prev_ts, prev_used)) = last_by_series.get(&key).copied() {
                    let dt_secs = (ts_ms - prev_ts) / 1000;
                    let delta = used - prev_used;
                    if dt_secs > 60 && dt_secs <= 4 * 3600 && delta > 0.2 {
                        let day_idx = local_dt.weekday().num_days_from_monday() as usize;
                        let block_idx = (local_dt.hour() as usize / 6).min(3);
                        weekday_totals[day_idx] += delta;
                        block_totals[block_idx] += delta;
                        intervals += 1;
                    }
                }
                last_by_series.insert(key, (ts_ms, used));
            }
        }

        if intervals < 4 {
            return Value::Null;
        }
        let max_day = weekday_totals.iter().copied().fold(0.0f64, f64::max);
        if max_day <= 0.0 {
            return Value::Null;
        }
        let shares: Vec<f64> = weekday_totals
            .iter()
            .map(|v| ((v / max_day) * 1000.0).round() / 1000.0)
            .collect();
        let day_names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
        let top_days: Vec<&str> = shares
            .iter()
            .enumerate()
            .filter(|(_, s)| **s >= 0.65)
            .map(|(i, _)| day_names[i])
            .collect();
        let peak_days_label = if top_days.is_empty() {
            let best = shares
                .iter()
                .enumerate()
                .max_by(|a, b| a.1.total_cmp(b.1))
                .map(|(i, _)| i)
                .unwrap_or(0);
            day_names[best].to_string()
        } else {
            top_days.join(" · ")
        };
        let blocks = ["12am–6am", "6am–12pm", "12pm–6pm", "6pm–12am"];
        let peak_block = block_totals
            .iter()
            .enumerate()
            .max_by(|a, b| a.1.total_cmp(b.1))
            .map(|(i, _)| blocks[i])
            .unwrap_or("12pm–6pm");

        json!({
            "weekdayShares": shares,
            "peakDaysLabel": peak_days_label,
            "peakWindowLabel": peak_block,
            "sampleIntervals": intervals,
        })
    }

    pub fn import_history_bytes(&mut self, bytes: &[u8]) -> Result<Value, String> {
        if !self.writable {
            return Err("Local history storage is currently read-only to protect an unreadable file.".into());
        }
        if bytes.is_empty() || bytes.len() > 64 * 1024 * 1024 {
            return Err("Import file is empty or exceeds the 64 MB safety limit.".into());
        }
        let parsed: Value = serde_json::from_slice(bytes)
            .map_err(|_| "Could not parse this JSON file as a PULSARBAR history archive.".to_string())?;

        let parse_ts = |val: &Value| -> Option<DateTime<Utc>> {
            if let Some(s) = val.as_str() {
                DateTime::parse_from_rfc3339(s)
                    .ok()
                    .map(|d| d.with_timezone(&Utc))
            } else if let Some(apple_ref) = val.as_f64().filter(|n| n.is_finite()) {
                // Swift Foundation Date encodes seconds since 2001-01-01T00:00:00Z (978307200).
                let unix = apple_ref + 978_307_200.0;
                DateTime::from_timestamp(unix.trunc() as i64, 0)
            } else {
                None
            }
        };

        let mut existing_keys: HashSet<String> = self
            .samples
            .iter()
            .filter_map(|s| {
                let p = s["provider"].as_str()?;
                let a = s["id"]
                    .as_str()
                    .or_else(|| s["accountId"].as_str())
                    .unwrap_or(p);
                let ts = s["fetchedAt"]
                    .as_str()
                    .and_then(|t| DateTime::parse_from_rfc3339(t).ok())
                    .map(|d| d.timestamp())?;
                Some(format!("{p}|{a}|{ts}"))
            })
            .collect();

        let mut added_samples = 0usize;
        let mut skipped_samples = 0usize;
        let known_ids: HashSet<&str> = self
            .saved
            .accounts
            .iter()
            .map(|a| a.id.as_str())
            .collect();
        let now_ms = Utc::now().timestamp_millis();
        let cutoff_26w_ms = now_ms - 26 * 604_800_000;
        let mut batch_samples: Vec<Value> = Vec::new();

        if let Some(samples) = parsed["samples"].as_array() {
            if samples.len() > 100_000 {
                return Err("Import file exceeds the 100,000 sample safety cap.".into());
            }
            for item in samples {
                let Some(provider) = item["provider"].as_str().filter(|p| PROVIDERS.contains(p)) else {
                    continue;
                };
                let snap = if item["snapshot"].is_object() {
                    &item["snapshot"]
                } else {
                    item
                };
                let Some(fetched_dt) = parse_ts(&snap["fetchedAt"]) else {
                    skipped_samples += 1;
                    continue;
                };
                if fetched_dt.timestamp_millis() < cutoff_26w_ms {
                    skipped_samples += 1;
                    continue;
                }
                let Some(raw_windows) = snap["windows"].as_array() else {
                    skipped_samples += 1;
                    continue;
                };
                if raw_windows.len() > 64 {
                    skipped_samples += 1;
                    continue;
                }
                let mut clean_windows = Vec::with_capacity(raw_windows.len());
                let mut valid = true;
                for w in raw_windows {
                    let Some(id) = w["id"].as_str() else { continue };
                    let title = w["title"].as_str().unwrap_or(id);
                    let Some(pct) = w["used"].as_f64().or_else(|| w["usedPercent"].as_f64()) else {
                        valid = false;
                        break;
                    };
                    if !pct.is_finite() || !(0.0..=100.0).contains(&pct) {
                        valid = false;
                        break;
                    }
                    let resets_at = parse_ts(&w["resetsAt"])
                        .map(|d| d.to_rfc3339_opts(chrono::SecondsFormat::Secs, true));
                    let window_ms = w["windowMs"]
                        .as_i64()
                        .filter(|ms| *ms > 0);
                    clean_windows.push(json!({
                        "id": id,
                        "title": title,
                        "used": pct,
                        "resetsAt": resets_at,
                        "windowMs": window_ms,
                    }));
                }
                if !valid || clean_windows.is_empty() {
                    skipped_samples += 1;
                    continue;
                }
                let acct_id = item["accountId"]
                    .as_str()
                    .or_else(|| item["id"].as_str())
                    .filter(|id| known_ids.contains(*id))
                    .unwrap_or(provider);
                let dedup_key = format!("{provider}|{acct_id}|{}", fetched_dt.timestamp());
                if !existing_keys.insert(dedup_key) {
                    skipped_samples += 1;
                    continue;
                }
                batch_samples.push(json!({
                    "id": acct_id,
                    "provider": provider,
                    "fetchedAt": fetched_dt.to_rfc3339_opts(chrono::SecondsFormat::Secs, true),
                    "plan": snap["plan"].as_str(),
                    "windows": clean_windows,
                    "credits": [],
                    "resets": [],
                }));
                added_samples += 1;
            }
        }
        if !batch_samples.is_empty() {
            self.samples.extend(batch_samples);
            self.samples.retain(|s| {
                millis(&s["fetchedAt"]).is_some_and(|d| d >= cutoff_26w_ms)
            });
            self.samples.sort_by_key(|s| millis(&s["fetchedAt"]).unwrap_or(0));
            if self.samples.len() > 100_000 {
                let drop_n = self.samples.len() - 100_000;
                self.samples.drain(..drop_n);
            }
        }

        let mut added_amp = 0usize;
        if let Some(reports) = parsed["ampReports"].as_array() {
            if reports.len() > 10_000 {
                return Err("Import file exceeds the 10,000 AMP report safety cap.".into());
            }
            let amp_cutoff_ms = now_ms - 53 * 604_800_000;
            let mut amp_index: HashMap<(String, String), Value> = HashMap::with_capacity(self.amp_reports.len());
            for ex in self.amp_reports.drain(..) {
                if millis(&ex["start"]).is_some_and(|t| t > amp_cutoff_ms) {
                    if let (Some(id), Some(start)) = (ex["id"].as_str(), ex["start"].as_str()) {
                        amp_index.insert((id.to_string(), start.to_string()), ex);
                    }
                }
            }
            for r in reports {
                let Some(start) = parse_ts(&r["start"]) else { continue };
                let Some(end) = parse_ts(&r["end"]) else { continue };
                if end < start || start.timestamp_millis() <= amp_cutoff_ms {
                    continue;
                }
                let acct_id = r["id"]
                    .as_str()
                    .or_else(|| r["accountId"].as_str())
                    .filter(|id| known_ids.contains(*id))
                    .unwrap_or("amp");
                let start_iso = start.to_rfc3339_opts(chrono::SecondsFormat::Millis, true);
                let end_iso = end.to_rfc3339_opts(chrono::SecondsFormat::Millis, true);
                let cost = r["cost"]
                    .as_f64()
                    .or_else(|| r["recordedCostUSD"].as_f64())
                    .or_else(|| r["recordedCostUsd"].as_f64())
                    .filter(|n| n.is_finite() && *n >= 0.0);
                let tokens = r["tokens"].as_u64();
                let orb_hours = r["orbHours"]
                    .as_f64()
                    .or_else(|| r["includedOrbHours"].as_f64())
                    .filter(|n| n.is_finite() && *n >= 0.0);
                if cost.is_none() && tokens.is_none() {
                    continue;
                }
                let key = (acct_id.to_string(), start_iso.clone());
                let existing_better = amp_index.get(&key).is_some_and(|ex| {
                    millis(&ex["end"]).unwrap_or(0) >= end.timestamp_millis()
                        && ex["cost"].as_f64().unwrap_or(-1.0) >= cost.unwrap_or(-1.0)
                });
                if existing_better {
                    continue;
                }
                if amp_index.len() >= 10_000 && !amp_index.contains_key(&key) {
                    continue;
                }
                amp_index.insert(
                    key,
                    json!({
                        "id": acct_id,
                        "start": start_iso,
                        "end": end_iso,
                        "retrievedAt": end_iso,
                        "cost": cost,
                        "tokens": tokens,
                        "orbHours": orb_hours,
                    }),
                );
                added_amp += 1;
            }
            let mut merged_amp: Vec<Value> = amp_index.into_values().collect();
            merged_amp.sort_by_key(|r| millis(&r["start"]).unwrap_or(0));
            self.amp_reports = merged_amp;
        }

        if added_samples == 0 && added_amp == 0 && skipped_samples == 0 {
            return Err("No valid PULSARBAR history samples were found in this file.".into());
        }
        if added_samples > 0 || added_amp > 0 {
            self.history_revision = self.history_revision.wrapping_add(1);
            self.history_dirty = true;
        }
        let summary_text = format!(
            "Merged {added_samples} new snapshot{}, {added_amp} AMP week{} ({skipped_samples} duplicate{} skipped).",
            if added_samples == 1 { "" } else { "s" },
            if added_amp == 1 { "" } else { "s" },
            if skipped_samples == 1 { "" } else { "s" },
        );
        Ok(json!({
            "addedSamples": added_samples,
            "skippedSamples": skipped_samples,
            "addedAmpReports": added_amp,
            "summaryText": summary_text,
        }))
    }

    fn observed_week_buckets(
        &self,
        account_id: &str,
        window_id: &str,
        desc_weeks: &[(DateTime<Utc>, DateTime<Utc>)],
    ) -> Vec<ObservedBucket> {
        let Some(earliest_ms) = desc_weeks.last().map(|(s, _)| s.timestamp_millis()) else {
            return vec![];
        };
        let Some(latest_ms) = desc_weeks.first().map(|(_, e)| e.timestamp_millis()) else {
            return vec![];
        };
        let mut points: Vec<(i64, &str, f64, Option<i64>, &Value)> = self
            .samples
            .iter()
            .filter_map(|s| {
                if s["id"].as_str() != Some(account_id) {
                    return None;
                }
                let fetched_str = s["fetchedAt"].as_str()?;
                let ts = millis(&s["fetchedAt"])?;
                if ts < earliest_ms || ts >= latest_ms {
                    return None;
                }
                let win = s["windows"]
                    .as_array()?
                    .iter()
                    .find(|w| w["id"].as_str() == Some(window_id))?;
                let used = win["used"].as_f64().filter(|u| u.is_finite() && (0.0..=100.0).contains(u))?;
                let reset_ms = millis(&win["resetsAt"]);
                Some((ts, fetched_str, used, reset_ms, s))
            })
            .collect();
        points.sort_by_key(|(ts, _, _, _, _)| *ts);

        let mut out = Vec::new();
        for (start, end) in desc_weeks {
            let start_ms = start.timestamp_millis();
            let end_ms = end.timestamp_millis();
            let mut peak = f64::NEG_INFINITY;
            let mut count = 0usize;
            let mut reset_drops = 0usize;
            let mut first: Option<String> = None;
            let mut last: Option<String> = None;
            let mut latest_credits = Value::Array(vec![]);
            let mut prev: Option<(f64, Option<i64>)> = None;

            for &(ts, fetched_str, used, reset_ms, sample) in &points {
                if ts < start_ms || ts >= end_ms {
                    continue;
                }
                if first.is_none() {
                    first = Some(fetched_str.to_string());
                }
                last = Some(fetched_str.to_string());
                latest_credits = sample["credits"].clone();
                if used > peak {
                    peak = used;
                }
                if let Some((prev_used, prev_reset)) = prev {
                    let dropped = used < prev_used - 0.5;
                    let shifted = prev_reset
                        .zip(reset_ms)
                        .is_some_and(|(a, b)| b - a > 300_000);
                    if dropped || shifted {
                        reset_drops += 1;
                    }
                }
                prev = Some((used, reset_ms));
                count += 1;
            }
            if count > 0 && peak.is_finite() {
                out.push(ObservedBucket {
                    start_ms,
                    peak,
                    count,
                    reset_drops,
                    first_reading: first,
                    last_reading: last,
                    latest_credits,
                });
            }
        }
        out
    }

    pub fn history_detail(
        &self,
        account_id: &str,
        window_id: Option<&str>,
        count: usize,
        selected_week: Option<&str>,
    ) -> Value {
        let count = count.clamp(1, 26);
        let desc = weeks_count(count);
        let asc: Vec<_> = desc.iter().copied().rev().collect();
        let current_start_ms = desc.first().map(|(s, _)| s.timestamp_millis());
        let account = self.saved.accounts.iter().find(|a| a.id == account_id);
        let provider = account.map(|a| a.provider.as_str()).unwrap_or("claude");

        if provider == "amp" {
            let mut by_start: HashMap<i64, &Value> = HashMap::new();
            for r in &self.amp_reports {
                if r["id"].as_str() == Some(account_id) {
                    if let Some(ms) = millis(&r["start"]) {
                        by_start.insert(ms, r);
                    }
                }
            }
            let mut costs = Vec::new();
            let mut tokens_sum = 0u64;
            let mut has_tokens = false;
            let mut orb_sum = 0.0f64;
            let mut has_orb = false;
            let mut latest_retrieved: Option<String> = None;

            let week_rows: Vec<Value> = asc
                .iter()
                .map(|(s, e)| {
                    let ms = s.timestamp_millis();
                    let rep = by_start.get(&ms).copied();
                    let cost = rep
                        .and_then(|r| r["cost"].as_f64())
                        .filter(|c| c.is_finite() && *c >= 0.0);
                    let tokens = rep.and_then(|r| r["tokens"].as_u64());
                    let orb = rep
                        .and_then(|r| r["orbHours"].as_f64())
                        .filter(|h| h.is_finite() && *h >= 0.0);
                    if let Some(c) = cost {
                        costs.push(c);
                    }
                    if let Some(t) = tokens {
                        tokens_sum = tokens_sum.saturating_add(t);
                        has_tokens = true;
                    }
                    if let Some(o) = orb {
                        orb_sum += o;
                        has_orb = true;
                    }
                    if let Some(ret) = rep.and_then(|r| r["retrievedAt"].as_str()) {
                        if latest_retrieved
                            .as_deref()
                            .is_none_or(|cur| millis(&json!(ret)) > millis(&json!(cur)))
                        {
                            latest_retrieved = Some(ret.to_string());
                        }
                    }
                    let partial = Some(ms) == current_start_ms
                        || rep
                            .and_then(|r| millis(&r["end"]))
                            .is_some_and(|em| em < e.timestamp_millis());
                    json!({
                        "start": s.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
                        "end": e.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
                        "cost": cost,
                        "tokens": tokens,
                        "orbHours": orb,
                        "isPartial": partial,
                        "isCurrent": Some(ms) == current_start_ms,
                    })
                })
                .collect();

            let wow_delta = if desc.len() > 2 {
                let last = by_start
                    .get(&desc[1].0.timestamp_millis())
                    .filter(|r| {
                        millis(&r["end"]).is_some_and(|em| em >= desc[1].1.timestamp_millis())
                    })
                    .and_then(|r| r["cost"].as_f64());
                let prev = by_start
                    .get(&desc[2].0.timestamp_millis())
                    .filter(|r| {
                        millis(&r["end"]).is_some_and(|em| em >= desc[2].1.timestamp_millis())
                    })
                    .and_then(|r| r["cost"].as_f64());
                last.zip(prev).map(|(l, p)| l - p)
            } else {
                None
            };

            let total_cost = (!costs.is_empty()).then(|| costs.iter().sum::<f64>());
            let average = total_cost.map(|t| t / costs.len() as f64);
            let peak = costs.iter().copied().reduce(f64::max);

            return json!({
                "accountId": account_id,
                "provider": "amp",
                "rangeWeeks": count,
                "windows": [],
                "windowId": "",
                "weeks": week_rows,
                "metrics": {
                    "wowDelta": wow_delta,
                    "average": average,
                    "peak": peak,
                    "recordedWeeks": costs.len(),
                    "totalCost": total_cost,
                    "totalTokens": has_tokens.then_some(tokens_sum),
                    "totalOrbHours": has_orb.then_some(orb_sum),
                },
                "latestRetrievedAt": latest_retrieved,
                "burnCurve": null,
                "latestCredits": [],
                "meta": self.history_meta(),
            });
        }

        let windows = self.archive_windows(account_id);
        let active_window = window_id
            .filter(|id| windows.iter().any(|(wid, _)| wid == id))
            .map(str::to_string)
            .or_else(|| windows.first().map(|(wid, _)| wid.clone()))
            .unwrap_or_default();

        let buckets = if active_window.is_empty() {
            vec![]
        } else {
            self.observed_week_buckets(account_id, &active_window, &desc)
        };
        let by_start: HashMap<i64, &ObservedBucket> =
            buckets.iter().map(|b| (b.start_ms, b)).collect();

        let week_rows: Vec<Value> = asc
            .iter()
            .map(|(s, e)| {
                let ms = s.timestamp_millis();
                let b = by_start.get(&ms).copied();
                json!({
                    "start": s.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
                    "end": e.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
                    "peak": b.map(|x| x.peak),
                    "count": b.map(|x| x.count).unwrap_or(0),
                    "resetDrops": b.map(|x| x.reset_drops).unwrap_or(0),
                    "firstReading": b.and_then(|x| x.first_reading.as_deref()),
                    "lastReading": b.and_then(|x| x.last_reading.as_deref()),
                    "isPartial": Some(ms) == current_start_ms,
                    "isCurrent": Some(ms) == current_start_ms,
                })
            })
            .collect();

        let wow_delta = if desc.len() > 2 {
            let last = by_start.get(&desc[1].0.timestamp_millis()).map(|b| b.peak);
            let prev = by_start.get(&desc[2].0.timestamp_millis()).map(|b| b.peak);
            last.zip(prev).map(|(l, p)| l - p)
        } else {
            None
        };
        let peaks: Vec<f64> = buckets.iter().map(|b| b.peak).collect();
        let average = (!peaks.is_empty()).then(|| peaks.iter().sum::<f64>() / peaks.len() as f64);
        let peak = peaks.iter().copied().reduce(f64::max);
        let high_pressure = buckets.iter().filter(|b| b.peak >= 90.0).count();
        let limit_hits = buckets.iter().filter(|b| b.peak >= 100.0).count();
        let total_resets: usize = buckets.iter().map(|b| b.reset_drops).sum();

        let target_week_ms = selected_week
            .and_then(|s| millis(&json!(s)))
            .filter(|ms| by_start.contains_key(ms))
            .or_else(|| buckets.first().map(|b| b.start_ms));

        let burn_curve = target_week_ms.and_then(|w_start_ms| {
            let (ws, we) = desc
                .iter()
                .find(|(s, _)| s.timestamp_millis() == w_start_ms)?;
            let we_ms = we.timestamp_millis();
            let mut pts: Vec<(i64, &str, f64, Option<i64>)> = self
                .samples
                .iter()
                .filter_map(|s| {
                    if s["id"].as_str() != Some(account_id) {
                        return None;
                    }
                    let ts = millis(&s["fetchedAt"])?;
                    if ts < w_start_ms || ts >= we_ms {
                        return None;
                    }
                    let win = s["windows"]
                        .as_array()?
                        .iter()
                        .find(|w| w["id"].as_str() == Some(active_window.as_str()))?;
                    let used = win["used"]
                        .as_f64()
                        .filter(|u| u.is_finite() && (0.0..=100.0).contains(u))?;
                    Some((ts, s["fetchedAt"].as_str()?, used, millis(&win["resetsAt"])))
                })
                .collect();
            pts.sort_by_key(|(ts, _, _, _)| *ts);
            let mut series = Vec::with_capacity(pts.len());
            let mut prev: Option<(f64, Option<i64>)> = None;
            for (ts, fetched, used, reset_ms) in pts {
                let is_drop = prev.is_some_and(|(pu, pr)| {
                    used < pu - 0.5 || pr.zip(reset_ms).is_some_and(|(a, b)| b - a > 300_000)
                });
                let offset_frac = ((ts - w_start_ms) as f64 / (we_ms - w_start_ms).max(1) as f64)
                    .clamp(0.0, 1.0);
                series.push(json!({
                    "fetchedAt": fetched,
                    "used": used,
                    "isResetDrop": is_drop,
                    "offset": offset_frac,
                }));
                prev = Some((used, reset_ms));
            }
            let b = by_start.get(&w_start_ms)?;
            Some(json!({
                "weekStart": ws.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
                "weekEnd": we.to_rfc3339_opts(chrono::SecondsFormat::Millis, true),
                "peak": b.peak,
                "count": b.count,
                "resetDrops": b.reset_drops,
                "points": series,
            }))
        });

        let latest_credits = buckets
            .first()
            .map(|b| b.latest_credits.clone())
            .unwrap_or_else(|| json!([]));
        let latest_reading_at = buckets.first().and_then(|b| b.last_reading.as_deref());

        json!({
            "accountId": account_id,
            "provider": provider,
            "rangeWeeks": count,
            "windows": windows.iter().map(|(id, title)| json!({"id": id, "title": title})).collect::<Vec<_>>(),
            "windowId": active_window,
            "weeks": week_rows,
            "metrics": {
                "wowDelta": wow_delta,
                "average": average,
                "peak": peak,
                "recordedWeeks": buckets.len(),
                "highPressureWeeks": high_pressure,
                "limitHitWeeks": limit_hits,
                "totalResets": total_resets,
            },
            "burnCurve": burn_curve,
            "latestCredits": latest_credits,
            "latestReadingAt": latest_reading_at,
            "meta": self.history_meta(),
        })
    }

    pub fn export_history_csv(
        &self,
        account_id: Option<&str>,
        window_id: Option<&str>,
        count: usize,
    ) -> String {
        let count = count.clamp(1, 26);
        let desc = weeks_count(count);
        if let Some(id) = account_id.filter(|s| !s.is_empty()) {
            let detail = self.history_detail(id, window_id, count, None);
            let provider = detail["provider"].as_str().unwrap_or("");
            if provider == "amp" {
                let mut lines =
                    vec!["week_start,recorded_cost_usd,tokens,included_orb_hours,partial".to_string()];
                if let Some(weeks) = detail["weeks"].as_array() {
                    for w in weeks.iter().rev() {
                        let start = w["start"].as_str().unwrap_or("").get(..10).unwrap_or("");
                        let cost = w["cost"]
                            .as_f64()
                            .map(|c| format!("{c:.2}"))
                            .unwrap_or_default();
                        let tokens = w["tokens"]
                            .as_u64()
                            .map(|t| t.to_string())
                            .unwrap_or_default();
                        let orb = w["orbHours"]
                            .as_f64()
                            .map(|o| format!("{o:.2}"))
                            .unwrap_or_default();
                        let partial = if w["cost"].is_null() {
                            String::new()
                        } else {
                            w["isPartial"].as_bool().unwrap_or(false).to_string()
                        };
                        lines.push(
                            [start, &cost, &tokens, &orb, &partial]
                                .into_iter()
                                .map(csv_escape)
                                .collect::<Vec<_>>()
                                .join(","),
                        );
                    }
                }
                return lines.join("\n") + "\n";
            }
            let wid = detail["windowId"].as_str().unwrap_or("");
            let mut lines = vec![
                "provider,window,week_start,peak_used_percent,readings,reset_drops,first_reading,last_reading"
                    .to_string(),
            ];
            if let Some(weeks) = detail["weeks"].as_array() {
                for w in weeks.iter().rev() {
                    let start = w["start"].as_str().unwrap_or("").get(..10).unwrap_or("");
                    let peak = w["peak"]
                        .as_f64()
                        .map(|p| format!("{p:.1}"))
                        .unwrap_or_default();
                    let readings = w["count"]
                        .as_u64()
                        .filter(|c| *c > 0)
                        .map(|c| c.to_string())
                        .unwrap_or_default();
                    let drops = w["count"]
                        .as_u64()
                        .filter(|c| *c > 0)
                        .map(|_| w["resetDrops"].as_u64().unwrap_or(0).to_string())
                        .unwrap_or_default();
                    let first = w["firstReading"].as_str().unwrap_or("");
                    let last = w["lastReading"].as_str().unwrap_or("");
                    lines.push(
                        [provider, wid, start, &peak, &readings, &drops, first, last]
                            .into_iter()
                            .map(csv_escape)
                            .collect::<Vec<_>>()
                            .join(","),
                    );
                }
            }
            return lines.join("\n") + "\n";
        }
        let overview = self.history_overview(count);
        let mut lines = vec!["provider,metric,week_start,value,unit,readings".to_string()];
        if let Some(rows) = overview["rows"].as_array() {
            for row in rows {
                let provider = row["provider"].as_str().unwrap_or("");
                let metric = row["metricTitle"].as_str().unwrap_or("");
                let unit = if provider == "amp" { "USD" } else { "%" };
                if let Some(cells) = row["cells"].as_array() {
                    for cell in cells {
                        if let Some(val) = cell["value"].as_f64() {
                            let start = cell["start"].as_str().unwrap_or("").get(..10).unwrap_or("");
                            let val_str = if provider == "amp" {
                                format!("{val:.2}")
                            } else {
                                format!("{val:.1}")
                            };
                            let readings = cell["sampleCount"].as_u64().unwrap_or(0).to_string();
                            lines.push(
                                [provider, metric, start, &val_str, unit, &readings]
                                    .into_iter()
                                    .map(csv_escape)
                                    .collect::<Vec<_>>()
                                    .join(","),
                            );
                        }
                    }
                }
            }
        }
        let _ = desc;
        lines.join("\n") + "\n"
    }

    pub fn export_history_json(&self, count: usize) -> Value {
        let count = count.clamp(1, 26);
        let desc = weeks_count(count);
        let cutoff = desc
            .last()
            .map(|(s, _)| s.timestamp_millis())
            .unwrap_or_else(|| Utc::now().timestamp_millis() - count as i64 * 604_800_000);
        let samples: Vec<Value> = self
            .samples
            .iter()
            .filter(|s| millis(&s["fetchedAt"]).is_some_and(|t| t >= cutoff))
            .map(|s| {
                json!({
                    "provider": s["provider"],
                    "fetchedAt": s["fetchedAt"],
                    "plan": s["plan"],
                    "windows": s["windows"],
                })
            })
            .collect();
        let amp_reports: Vec<Value> = self
            .amp_reports
            .iter()
            .filter(|r| millis(&r["start"]).is_some_and(|t| t >= cutoff))
            .map(|r| {
                json!({
                    "start": r["start"],
                    "end": r["end"],
                    "cost": r["cost"],
                    "tokens": r["tokens"],
                    "orbHours": r["orbHours"],
                })
            })
            .collect();
        json!({
            "exportedAt": Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true),
            "rangeWeeks": count,
            "samples": samples,
            "ampReports": amp_reports,
        })
    }
}

struct ObservedBucket {
    start_ms: i64,
    peak: f64,
    count: usize,
    reset_drops: usize,
    first_reading: Option<String>,
    last_reading: Option<String>,
    latest_credits: Value,
}

pub fn valid_github_slug(s: &str) -> bool {
    !s.is_empty()
        && s.len() <= 100
        && !s.contains("..")
        && s.bytes()
            .next()
            .is_some_and(|b| b.is_ascii_alphanumeric())
        && s.bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
}

pub fn parse_semver(tag: &str) -> Option<(u64, u64, u64)> {
    let trimmed = tag.strip_prefix('v').unwrap_or(tag);
    let mut parts = trimmed.split('.');
    let major = parts.next()?.parse::<u64>().ok()?;
    let minor = parts.next()?.parse::<u64>().ok()?;
    let patch = parts.next()?.parse::<u64>().ok()?;
    if parts.next().is_some() {
        return None;
    }
    Some((major, minor, patch))
}

pub fn validate_release_response(body: &[u8], owner: &str, repo: &str, current: &str) -> Value {
    if !valid_github_slug(owner) || !valid_github_slug(repo) {
        return json!({"status": "unconfigured", "current": current});
    }
    if body.len() > 512 * 1024 {
        return json!({"status": "unavailable", "current": current, "message": "Oversized release response."});
    }
    let Ok(payload) = serde_json::from_slice::<Value>(body) else {
        return json!({"status": "unavailable", "current": current, "message": "Release metadata could not be verified."});
    };
    if payload["draft"] != false || payload["prerelease"] != false {
        return json!({"status": "unavailable", "current": current, "message": "Latest release is not a published release."});
    }
    let Some(tag) = payload["tag_name"].as_str() else {
        return json!({"status": "unavailable", "current": current, "message": "Missing release tag."});
    };
    let Some(candidate) = parse_semver(tag) else {
        return json!({"status": "unavailable", "current": current, "message": "Invalid release version tag."});
    };
    let expected_url = format!("https://github.com/{owner}/{repo}/releases/tag/{tag}");
    if payload["html_url"].as_str() != Some(expected_url.as_str()) {
        return json!({"status": "unavailable", "current": current, "message": "Untrusted release link."});
    }
    let has_checksums = payload["assets"]
        .as_array()
        .into_iter()
        .flatten()
        .any(|a| {
            a["name"].as_str() == Some("SHA256SUMS")
                && a["state"].as_str() == Some("uploaded")
                && a["size"].as_u64().is_some_and(|n| n > 0)
                && a["digest"].as_str().is_some_and(|d| {
                    d.len() == 71
                        && d.starts_with("sha256:")
                        && d[7..].bytes().all(|b| b.is_ascii_hexdigit())
                })
        });
    if !has_checksums {
        return json!({"status": "unavailable", "current": current, "message": "Latest release is missing verified SHA256SUMS."});
    }
    let clean = tag.strip_prefix('v').unwrap_or(tag);
    if parse_semver(current).is_some_and(|cur| candidate > cur) {
        json!({"status": "updateAvailable", "current": current, "latest": clean, "tag": tag, "url": expected_url})
    } else {
        json!({"status": "upToDate", "current": current, "latest": clean})
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DesktopAlert {
    pub id: String,
    pub title: String,
    pub body: String,
}

#[derive(Default)]
pub struct AlertEvaluator {
    prior_windows: HashMap<String, (f64, Option<i64>)>,
    notified: HashSet<String>,
    notified_order: Vec<String>,
}

impl AlertEvaluator {
    fn mark(&mut self, key: String) -> bool {
        if !self.notified.insert(key.clone()) {
            return false;
        }
        self.notified_order.push(key);
        if self.notified_order.len() > 256 {
            let overflow = self.notified_order.len() - 256;
            for old in self.notified_order.drain(..overflow) {
                self.notified.remove(&old);
            }
        }
        true
    }

    pub fn evaluate(&mut self, readings: &[Value], settings: &Value, now: DateTime<Utc>) -> Vec<DesktopAlert> {
        let enabled = settings["alertsEnabled"].as_bool().unwrap_or(false);
        let warn_pct = settings["alertsWarnThreshold"].as_f64().unwrap_or(85.0).clamp(50.0, 95.0);
        let notify_reset = settings["alertsNotifyOnReset"].as_bool().unwrap_or(true);
        let notify_expiring = settings["alertsNotifyOnExpiring"].as_bool().unwrap_or(true);
        let quiet_now = is_quiet_hour(settings, now.with_timezone(&Local).hour());
        let now_ms = now.timestamp_millis();
        let snoozed = |acct: &str| -> bool {
            settings["snoozedUntil"][acct]
                .as_i64()
                .is_some_and(|exp| exp > now_ms)
        };
        let mut out = Vec::new();

        for reading in readings {
            if reading["error"].is_string() {
                continue;
            }
            let Some(fetched_ms) = millis(&reading["fetchedAt"]) else {
                continue;
            };
            if now_ms - fetched_ms > 3_600_000 {
                continue;
            }
            let acct_id = reading["id"].as_str().unwrap_or("");
            let prov = reading["provider"].as_str().unwrap_or("");
            let prov_name = provider_name(prov);
            let muted = quiet_now || snoozed(acct_id);

            if let Some(windows) = reading["windows"].as_array() {
                for w in windows {
                    let Some(wid) = w["id"].as_str() else { continue };
                    let Some(used) = w["used"]
                        .as_f64()
                        .or_else(|| w["usedPercent"].as_f64())
                        .filter(|n| n.is_finite())
                    else {
                        continue;
                    };
                    let title = w["title"].as_str().unwrap_or(wid);
                    let reset_ms = millis(&w["resetsAt"]);
                    let reset_bucket = reset_ms.map(|ms| (ms / 300_000) * 300_000);
                    let wkey = format!("{acct_id}.{wid}");
                    let prior = self.prior_windows.insert(wkey.clone(), (used, reset_bucket));

                    if !enabled || muted {
                        continue;
                    }
                    let cycle = reset_bucket.map(|b| b.to_string()).unwrap_or_else(|| "open".into());

                    if notify_reset {
                        if let Some((prev_used, prev_bucket)) = prior {
                            let was_high = prev_used >= 60.0;
                            let dropped = used <= 15.0 && prev_used - used >= 45.0;
                            let new_cycle = prev_bucket
                                .zip(reset_bucket)
                                .is_some_and(|(a, b)| b > a + 300_000);
                            if was_high && (dropped || new_cycle) {
                                let key = format!("reset:{wkey}:{cycle}");
                                if self.mark(key.clone()) {
                                    out.push(DesktopAlert {
                                        id: key,
                                        title: format!("{prov_name} limit reset"),
                                        body: format!(
                                            "{title} is back to {}% remaining.",
                                            (100.0 - used).clamp(0.0, 100.0).round() as i64
                                        ),
                                    });
                                }
                            }
                        }
                    }

                    if reset_ms.is_some_and(|r| r <= now_ms) {
                        continue;
                    }

                    if used >= 100.0 {
                        let key = format!("limit:{wkey}:{cycle}");
                        if self.mark(key.clone()) {
                            out.push(DesktopAlert {
                                id: key,
                                title: format!("{prov_name} limit reached"),
                                body: format!("{prov_name} · {title} hit 100%."),
                            });
                        }
                    } else if used >= warn_pct {
                        let key = format!("warn:{wkey}:{cycle}:{}", warn_pct as i64);
                        if self.mark(key.clone()) {
                            out.push(DesktopAlert {
                                id: key,
                                title: format!("{prov_name} at {}%", used.round() as i64),
                                body: format!(
                                    "{prov_name} · {title} has {}% left.",
                                    (100.0 - used).clamp(0.0, 100.0).round() as i64
                                ),
                            });
                        }
                    }
                }
            }

            if enabled && !muted && notify_expiring {
                if let Some(resets) = reading["resets"]
                    .as_array()
                    .or_else(|| reading["manualResets"].as_array())
                {
                    for r in resets {
                        let Some(exp_ms) = millis(&r["expiresAt"]) else { continue };
                        let rem = exp_ms - now_ms;
                        if rem > 0 && rem <= 48 * 3_600_000 {
                            let rid = r["id"].as_str().unwrap_or("reset");
                            let key = format!("mreset:{acct_id}:{rid}:{}", exp_ms / 3_600_000);
                            if self.mark(key.clone()) {
                                let hours = (rem / 3_600_000).max(1);
                                out.push(DesktopAlert {
                                    id: key,
                                    title: format!("{prov_name} manual reset expiring"),
                                    body: format!("Unused manual reset expires in ~{hours}h."),
                                });
                            }
                        }
                    }
                }
            }
        }
        out
    }
}

pub fn highest_pressure_label(readings: &[Value], settings: &Value, now: DateTime<Utc>) -> Option<String> {
    let now_ms = now.timestamp_millis();
    let show_used = settings["showUsed"].as_bool().unwrap_or(true);
    let mut best: Option<(&str, f64)> = None;
    for r in readings {
        if r["error"].is_string() {
            continue;
        }
        let Some(fetched_ms) = millis(&r["fetchedAt"]) else {
            continue;
        };
        if now_ms - fetched_ms > 3_600_000 {
            continue;
        }
        let prov = r["provider"].as_str().unwrap_or("");
        if let Some(windows) = r["windows"].as_array() {
            let live: Vec<&Value> = windows
                .iter()
                .filter(|w| millis(&w["resetsAt"]).is_none_or(|t| t > now_ms))
                .collect();
            let pool: Vec<&Value> = if prov == "gemini" {
                let g: Vec<&Value> = live
                    .iter()
                    .copied()
                    .filter(|w| {
                        w["title"]
                            .as_str()
                            .unwrap_or("")
                            .to_ascii_lowercase()
                            .contains("gemini")
                    })
                    .collect();
                if g.is_empty() { live } else { g }
            } else {
                live
            };
            for w in pool {
                if let Some(used) = w["used"]
                    .as_f64()
                    .or_else(|| w["usedPercent"].as_f64())
                    .filter(|n| n.is_finite())
                {
                    if best.is_none_or(|(_, cur)| used > cur) {
                        best = Some((prov, used));
                    }
                }
            }
        }
    }
    let (prov, used) = best?;
    let val = if show_used { used } else { (100.0 - used).clamp(0.0, 100.0) };
    let suffix = if show_used { "used" } else { "left" };
    Some(format!("{} {}% {}", provider_name(prov), val.round() as i64, suffix))
}

pub fn is_quiet_hour(settings: &Value, hour: u32) -> bool {
    if !settings["alertsQuietEnabled"].as_bool().unwrap_or(false) {
        return false;
    }
    let start = settings["alertsQuietStart"].as_u64().unwrap_or(22).min(23) as u32;
    let end = settings["alertsQuietEnd"].as_u64().unwrap_or(8).min(23) as u32;
    if start == end {
        return false;
    }
    if start < end {
        hour >= start && hour < end
    } else {
        hour >= start || hour < end
    }
}

pub fn best_headroom(readings: &[Value], now: DateTime<Utc>) -> Value {
    let now_ms = now.timestamp_millis();
    let mut candidates: Vec<(f64, i64, Value)> = Vec::new();
    for r in readings {
        if r["error"].is_string() {
            continue;
        }
        let Some(fetched_ms) = millis(&r["fetchedAt"]) else {
            continue;
        };
        if now_ms - fetched_ms > 3_600_000 {
            continue;
        }
        let prov = r["provider"].as_str().unwrap_or("");
        let Some(windows) = r["windows"].as_array() else {
            continue;
        };
        let live: Vec<&Value> = windows
            .iter()
            .filter(|w| millis(&w["resetsAt"]).is_none_or(|t| t > now_ms))
            .collect();
        let pool: Vec<&Value> = if prov == "gemini" {
            let g: Vec<&Value> = live
                .iter()
                .copied()
                .filter(|w| w["title"].as_str().unwrap_or("").to_ascii_lowercase().contains("gemini"))
                .collect();
            if g.is_empty() { live } else { g }
        } else {
            live
        };
        let tightest = pool.into_iter().max_by(|a, b| {
            let ua = a["used"].as_f64().or_else(|| a["usedPercent"].as_f64()).unwrap_or(0.0);
            let ub = b["used"].as_f64().or_else(|| b["usedPercent"].as_f64()).unwrap_or(0.0);
            ua.total_cmp(&ub)
        });
        let Some(w) = tightest else { continue };
        let used = w["used"].as_f64().or_else(|| w["usedPercent"].as_f64()).unwrap_or(0.0);
        if !used.is_finite() {
            continue;
        }
        let headroom = (100.0 - used).clamp(0.0, 100.0);
        let reset_ms = millis(&w["resetsAt"]).unwrap_or(i64::MAX);
        candidates.push((
            headroom,
            reset_ms,
            json!({
                "provider": prov,
                "providerName": provider_name(prov),
                "headroomPercent": (headroom * 10.0).round() / 10.0,
                "tightestWindow": w["title"].as_str().unwrap_or("Weekly"),
                "resetsAt": w["resetsAt"].as_str(),
            }),
        ));
    }
    candidates.sort_by(|a, b| b.0.total_cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    candidates.into_iter().next().map(|(_, _, v)| v).unwrap_or(Value::Null)
}

pub fn upcoming_events(data: &Data, now: DateTime<Utc>, limit: usize) -> Vec<Value> {
    let now_ms = now.timestamp_millis();
    let horizon_ms = (now + Duration::days(35)).timestamp_millis();
    let mut events: Vec<(i64, Value)> = Vec::new();

    for (acct_idx, r) in data.readings.iter().enumerate() {
        if r["error"].is_string() {
            continue;
        }
        let Some(fetched_ms) = millis(&r["fetchedAt"]) else {
            continue;
        };
        if now_ms - fetched_ms > 86_400_000 {
            continue;
        }
        let prov = r["provider"].as_str().unwrap_or("");
        let pname = provider_name(prov);
        if let Some(windows) = r["windows"].as_array() {
            for (win_idx, w) in windows.iter().enumerate() {
                let Some(reset_ms) = millis(&w["resetsAt"]) else { continue };
                if reset_ms <= now_ms || reset_ms > horizon_ms {
                    continue;
                }
                let title = w["title"].as_str().unwrap_or("Limit");
                let lower = title.to_ascii_lowercase();
                let is_5h = lower.contains("5-hour") || lower.contains("5h") || lower.contains("session");
                let used = w["used"].as_f64().or_else(|| w["usedPercent"].as_f64()).unwrap_or(0.0);
                let dt = DateTime::from_timestamp_millis(reset_ms)
                    .map(|d| d.to_rfc3339_opts(chrono::SecondsFormat::Secs, true))
                    .unwrap_or_default();
                events.push((
                    reset_ms,
                    json!({
                        "id": format!("win-{prov}-{acct_idx}-{win_idx}-{reset_ms}"),
                        "provider": prov,
                        "title": format!("{pname} · {}", if is_5h { "5h" } else { "Weekly" }),
                        "badge": if is_5h { "5h reset" } else { "Weekly reset" },
                        "detail": format!("{}% used", used.round() as i64),
                        "date": dt,
                        "kind": if is_5h { "sessionReset" } else { "weeklyReset" },
                    }),
                ));
            }
        }
        if let Some(resets) = r["resets"].as_array().or_else(|| r["manualResets"].as_array()) {
            for (mr_idx, mr) in resets.iter().enumerate() {
                let Some(exp_ms) = millis(&mr["expiresAt"]) else { continue };
                if exp_ms <= now_ms || exp_ms > horizon_ms {
                    continue;
                }
                let dt = DateTime::from_timestamp_millis(exp_ms)
                    .map(|d| d.to_rfc3339_opts(chrono::SecondsFormat::Secs, true))
                    .unwrap_or_default();
                events.push((
                    exp_ms,
                    json!({
                        "id": format!("mreset-{prov}-{acct_idx}-{mr_idx}-{exp_ms}"),
                        "provider": prov,
                        "title": format!("{pname} · Manual reset expires"),
                        "badge": "Reset voucher",
                        "detail": "Unused manual reset",
                        "date": dt,
                        "kind": "manualResetExpiry",
                    }),
                ));
            }
        }
    }

    for (acct_idx, acct) in data.saved.accounts.iter().enumerate() {
        let reported = data.saved.settings["reportedRenewalDates"][&acct.id].as_str();
        let manual = data.saved.settings["renewalDates"][&acct.id].as_str();
        let date_str = reported.or(manual);
        if let Some(ds) = date_str {
            if let Ok(nd) = chrono::NaiveDate::parse_from_str(ds, "%Y-%m-%d") {
                let today = now.date_naive();
                let target = if reported.is_some() && nd >= today {
                    nd
                } else {
                    let day = nd.day();
                    let mut y = today.year();
                    let mut m = today.month();
                    let clamp = |yr: i32, mo: u32, d: u32| -> chrono::NaiveDate {
                        let next_m = if mo == 12 { (yr + 1, 1) } else { (yr, mo + 1) };
                        let last_day = chrono::NaiveDate::from_ymd_opt(next_m.0, next_m.1, 1)
                            .unwrap()
                            .pred_opt()
                            .unwrap()
                            .day();
                        chrono::NaiveDate::from_ymd_opt(yr, mo, d.min(last_day)).unwrap()
                    };
                    let mut candidate = clamp(y, m, day);
                    if candidate < today {
                        if m == 12 { y += 1; m = 1; } else { m += 1; }
                        candidate = clamp(y, m, day);
                    }
                    candidate
                };
                if let Some(dt) = target.and_hms_opt(9, 0, 0).map(|n| n.and_utc()) {
                    let ms = dt.timestamp_millis();
                    if ms >= now_ms - 86_400_000 && ms <= horizon_ms {
                        let cost = data.saved.settings["monthlyCosts"][&acct.id]
                            .as_f64()
                            .map(|c| format!("${c:.0}/mo"))
                            .unwrap_or_else(|| "Monthly billing".into());
                        events.push((
                            ms,
                            json!({
                                "id": format!("bill-{}-{acct_idx}-{ms}", acct.provider),
                                "provider": acct.provider,
                                "title": format!("{} subscription renews", provider_name(&acct.provider)),
                                "badge": "Billing",
                                "detail": cost,
                                "date": dt.to_rfc3339_opts(chrono::SecondsFormat::Secs, true),
                                "kind": "subscriptionRenewal",
                            }),
                        ));
                    }
                }
            }
        }
    }

    events.sort_by_key(|(ms, _)| *ms);
    events.into_iter().take(limit).map(|(_, v)| v).collect()
}

pub fn export_calendar_ics(events: &[Value], now: DateTime<Utc>) -> String {
    let stamp = now.format("%Y%m%dT%H%M%SZ").to_string();
    let esc = |s: &str| -> String {
        let mut out = String::with_capacity(s.len());
        for ch in s.chars() {
            match ch {
                '\\' => out.push_str("\\\\"),
                ';' => out.push_str("\\;"),
                ',' => out.push_str("\\,"),
                '\n' => out.push_str("\\n"),
                '\r' => {}
                c if c.is_control() => {}
                c => out.push(c),
            }
        }
        out
    };
    let safe_uid = |s: &str, idx: usize| -> String {
        let clean: String = s
            .chars()
            .filter(|c| c.is_ascii_alphanumeric() || matches!(*c, '-' | '_'))
            .take(64)
            .collect();
        if clean.is_empty() {
            format!("event-{idx}")
        } else {
            clean
        }
    };
    let mut lines = vec![
        "BEGIN:VCALENDAR".to_string(),
        "VERSION:2.0".to_string(),
        "PRODID:-//PULSARBAR//Reset & Renewal Timeline//EN".to_string(),
        "CALSCALE:GREGORIAN".to_string(),
        "METHOD:PUBLISH".to_string(),
    ];
    for (idx, ev) in events.iter().enumerate() {
        let Some(date_str) = ev["date"].as_str() else { continue };
        let Ok(dt) = DateTime::parse_from_rfc3339(date_str) else { continue };
        let start = dt.with_timezone(&Utc).format("%Y%m%dT%H%M%SZ").to_string();
        let end = (dt.with_timezone(&Utc) + Duration::minutes(30))
            .format("%Y%m%dT%H%M%SZ")
            .to_string();
        let uid = format!(
            "{}@pulsarbar.local",
            safe_uid(ev["id"].as_str().unwrap_or("event"), idx)
        );
        let title = ev["title"].as_str().unwrap_or("PULSARBAR Event");
        let detail = ev["detail"].as_str().unwrap_or("");
        let kind = ev["kind"].as_str().unwrap_or("");
        lines.push("BEGIN:VEVENT".into());
        lines.push(format!("UID:{uid}"));
        lines.push(format!("DTSTAMP:{stamp}"));
        lines.push(format!("DTSTART:{start}"));
        lines.push(format!("DTEND:{end}"));
        lines.push(format!("SUMMARY:{}", esc(&format!("PULSARBAR: {title}"))));
        lines.push(format!("DESCRIPTION:{}", esc(detail)));
        if matches!(kind, "manualResetExpiry" | "subscriptionRenewal") {
            lines.push("BEGIN:VALARM".into());
            lines.push("TRIGGER:-P1D".into());
            lines.push("ACTION:DISPLAY".into());
            lines.push(format!("DESCRIPTION:{}", esc(title)));
            lines.push("END:VALARM".into());
        }
        lines.push("END:VEVENT".into());
    }
    lines.push("END:VCALENDAR".into());
    lines.join("\r\n") + "\r\n"
}

fn md_escape(s: &str) -> String {
    s.chars()
        .filter(|c| !c.is_control())
        .map(|c| if c == '|' { '·' } else { c })
        .collect()
}

pub fn weekly_markdown_digest(data: &Data, count: usize, local_agents: Option<&Value>) -> String {
    let ov = data.history_overview(count);
    let date_label = Utc::now().format("%b %-d, %Y");
    let mut lines = vec![
        format!("# PULSARBAR Weekly Digest ({date_label})"),
        String::new(),
        format!("- **Window**: Last {count} calendar weeks (Monday – Sunday)"),
        format!("- **Local snapshots**: {}", data.samples.len()),
    ];
    if let Some(est) = ov["summary"]["estimatedMonthlySpend"].as_f64() {
        lines.push(format!("- **Est. monthly spend**: ${est:.2}"));
    } else if let Some(amp) = ov["summary"]["ampSpend"].as_f64() {
        lines.push(format!("- **AMP spend ({count}W)**: ${amp:.2}"));
    }
    if let Some(days) = ov["burnRhythm"]["peakDaysLabel"].as_str() {
        let win = ov["burnRhythm"]["peakWindowLabel"].as_str().unwrap_or("");
        lines.push(format!(
            "- **Peak burn rhythm**: {} · {}",
            md_escape(days),
            md_escape(win)
        ));
    }
    lines.push(String::new());
    lines.push(format!("## Provider Pressure ({count}W)"));
    lines.push("| Provider | Metric | Peak | Average | WoW |".into());
    lines.push("| :--- | :--- | ---: | ---: | ---: |".into());
    if let Some(rows) = ov["rows"].as_array() {
        for r in rows {
            if r["recordedWeeks"].as_u64().unwrap_or(0) == 0 {
                continue;
            }
            lines.push(format!(
                "| {} | {} | {} | {} | {} |",
                md_escape(r["providerName"].as_str().unwrap_or("")),
                md_escape(r["metricTitle"].as_str().unwrap_or("")),
                md_escape(r["peakLabel"].as_str().unwrap_or("—")),
                md_escape(r["averageLabel"].as_str().unwrap_or("—")),
                md_escape(r["wowLabel"].as_str().unwrap_or("—")),
            ));
        }
    }
    if let Some(signals) = ov["rightSizing"].as_array().filter(|s| !s.is_empty()) {
        lines.push(String::new());
        lines.push("## Plan Right-Sizing Signals".into());
        for s in signals {
            lines.push(format!(
                "- **{} — {}**: {}",
                md_escape(s["providerName"].as_str().unwrap_or("")),
                md_escape(s["headline"].as_str().unwrap_or("")),
                md_escape(s["detail"].as_str().unwrap_or(""))
            ));
        }
    }
    if let Some(agents) = local_agents.filter(|a| a["hasActivity"] == true) {
        let tok = agents["tokens7d"].as_u64().unwrap_or(0);
        let tok_fmt = if tok >= 1_000_000_000 {
            format!("{:.2}B", tok as f64 / 1e9)
        } else if tok >= 1_000_000 {
            format!("{:.1}M", tok as f64 / 1e6)
        } else {
            format!("{}k", tok / 1000)
        };
        let sess = agents["sessions7d"].as_u64().unwrap_or(0);
        let usd = agents["estimatedApiEquivalent7dUsd"].as_f64().unwrap_or(0.0);
        lines.push(String::new());
        lines.push("## Local Coding Agents (7d)".into());
        lines.push(format!("- **Combined**: {sess} sessions · {tok_fmt} tokens · ~${usd:.2} API equiv."));
    }
    lines.join("\n") + "\n"
}

pub fn build_fast_snapshot(data: &Data, local_agents: Option<&Value>, now: DateTime<Utc>) -> Value {
    let now_ms = now.timestamp_millis();
    let order_val = normalize_order(&data.saved.settings["order"]);
    let order: Vec<&str> = order_val
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(Value::as_str)
        .collect();
    let mut rows = Vec::new();
    for prov in order {
        for r in data
            .readings
            .iter()
            .filter(|r| r["provider"].as_str() == Some(prov) && r["error"].is_null())
        {
            let Some(fetched_ms) = millis(&r["fetchedAt"]) else {
                continue;
            };
            if now_ms - fetched_ms > 86_400_000 {
                continue;
            }
            let Some(windows) = r["windows"].as_array() else {
                continue;
            };
            let live: Vec<&Value> = windows
                .iter()
                .filter(|w| millis(&w["resetsAt"]).is_none_or(|t| t > now_ms))
                .collect();
            let pool: Vec<&Value> = if prov == "gemini" {
                let g: Vec<&Value> = live
                    .iter()
                    .copied()
                    .filter(|w| {
                        w["title"]
                            .as_str()
                            .unwrap_or("")
                            .to_ascii_lowercase()
                            .contains("gemini")
                    })
                    .collect();
                if g.is_empty() { live } else { g }
            } else {
                live
            };
            for w in pool {
                let Some(used) = w["used"]
                    .as_f64()
                    .or_else(|| w["usedPercent"].as_f64())
                    .filter(|n| n.is_finite() && (0.0..=100.0).contains(n))
                else {
                    continue;
                };
                let title = w["title"].as_str().unwrap_or("Weekly");
                rows.push(json!({
                    "provider": prov,
                    "title": provider_name(prov),
                    "bucketLabel": title,
                    "usedPercent": (used * 10.0).round() / 10.0,
                    "resetsAt": w["resetsAt"].as_str(),
                    "windowDuration": w["windowMs"].as_i64().map(|ms| ms / 1000),
                }));
            }
        }
    }
    let upcoming = upcoming_events(data, now, 10);
    let mut snap = json!({
        "version": 1,
        "updatedAt": now.to_rfc3339_opts(chrono::SecondsFormat::Secs, true),
        "rows": rows,
        "upcomingEvents": upcoming,
    });
    if let Some(agents) = local_agents.filter(|a| a["hasActivity"] == true) {
        snap["localAgents24h"] = json!({
            "sessions": agents["sessions24h"].as_u64().unwrap_or(0),
            "tokens": agents["tokens24h"].as_u64().unwrap_or(0),
            "estimatedApiUsd": agents["estimatedApiEquivalent24hUsd"].as_f64().unwrap_or(0.0),
        });
    }
    snap
}

pub fn safe_host_slug() -> String {
    let raw = std::env::var("COMPUTERNAME")
        .or_else(|_| std::env::var("HOSTNAME"))
        .unwrap_or_else(|_| "desktop".into())
        .to_ascii_lowercase();
    let clean: String = raw
        .chars()
        .filter(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || *c == '-')
        .take(32)
        .collect();
    if clean.is_empty() {
        "desktop".into()
    } else {
        clean
    }
}

pub const MAX_SYNC_PEERS: usize = 32;

pub fn own_sync_filename(host_slug: &str) -> String {
    let clean_host: String = host_slug
        .chars()
        .filter(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || *c == '-')
        .take(32)
        .collect();
    format!(
        "pulsarbar-{}.json",
        if clean_host.is_empty() { "desktop" } else { &clean_host }
    )
}

pub fn read_sync_folder_peers(
    folder: &Path,
    host_slug: &str,
    seen: &mut HashMap<String, (SystemTime, u64)>,
) -> Result<(Vec<Vec<u8>>, usize), String> {
    let meta = fs::symlink_metadata(folder)
        .map_err(|_| "Sync folder does not exist or cannot be accessed.".to_string())?;
    if linked(&meta) || !meta.is_dir() {
        return Err("Sync folder must be a real directory (symlinks are rejected).".into());
    }
    let own_name = own_sync_filename(host_slug);
    let mut payloads = Vec::new();
    let mut total_peers = 0usize;
    if let Ok(entries) = fs::read_dir(folder) {
        for entry in entries.flatten() {
            if total_peers >= MAX_SYNC_PEERS {
                break;
            }
            let p = entry.path();
            let Some(name) = p.file_name().and_then(|n| n.to_str()) else { continue };
            if !name.starts_with("pulsarbar-") || !name.ends_with(".json") || name == own_name {
                continue;
            }
            let Some((f, file_len)) =
                pulsarbar_providers::process::safe_open_readonly(&p, Some(64 * 1024 * 1024))
            else {
                continue;
            };
            if file_len == 0 {
                continue;
            }
            total_peers += 1;
            let fp = f
                .metadata()
                .ok()
                .and_then(|m| m.modified().ok())
                .map(|m| (m, file_len));
            if let Some(fp_val) = fp {
                if seen.get(name) == Some(&fp_val) {
                    continue;
                }
            }
            let mut buf = Vec::with_capacity((file_len.min(64 * 1024 * 1024)) as usize);
            if f.take(64 * 1024 * 1024 + 1).read_to_end(&mut buf).is_err()
                || buf.len() > 64 * 1024 * 1024
            {
                continue;
            }
            if let Some(fp_val) = fp {
                seen.insert(name.to_string(), fp_val);
            }
            payloads.push(buf);
        }
    }
    Ok((payloads, total_peers))
}

pub fn write_sync_snapshot(folder: &Path, host_slug: &str, payload: &[u8]) -> Result<String, String> {
    let meta = fs::symlink_metadata(folder)
        .map_err(|_| "Sync folder does not exist or cannot be accessed.".to_string())?;
    if linked(&meta) || !meta.is_dir() {
        return Err("Sync folder must be a real directory (symlinks are rejected).".into());
    }
    let own_name = own_sync_filename(host_slug);
    let own_path = folder.join(&own_name);
    if let Ok(em) = fs::symlink_metadata(&own_path) {
        if linked(&em) || !em.is_file() {
            return Err("Refusing to overwrite a symlink inside the sync folder.".into());
        }
    }
    let tmp = folder.join(format!(".{}.tmp", uuid::Uuid::new_v4()));
    let mut opts = fs::OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    let mut f = opts
        .open(&tmp)
        .map_err(|_| "Could not write sync snapshot.".to_string())?;
    let wres = f.write_all(payload).and_then(|_| f.sync_all());
    drop(f);
    if wres.is_err() || fs::rename(&tmp, &own_path).is_err() {
        let _ = fs::remove_file(&tmp);
        return Err("Could not save sync snapshot cleanly.".into());
    }
    Ok(own_name)
}

#[cfg(test)]
pub fn sync_history_with_folder(data: &mut Data, folder: &Path, host_slug: &str) -> Result<Value, String> {
    let mut seen = HashMap::new();
    let (peer_blobs, _) = read_sync_folder_peers(folder, host_slug, &mut seen)?;
    let mut peers = 0usize;
    let mut added_samples = 0usize;
    let mut added_amp = 0usize;
    for buf in peer_blobs {
        if let Ok(summary) = data.import_history_bytes(&buf) {
            peers += 1;
            added_samples += summary["addedSamples"].as_u64().unwrap_or(0) as usize;
            added_amp += summary["addedAmpReports"].as_u64().unwrap_or(0) as usize;
        }
    }
    let payload = serde_json::to_vec(&data.export_history_json(26))
        .map_err(|_| "Could not encode sync snapshot.".to_string())?;
    let own_name = write_sync_snapshot(folder, host_slug, &payload)?;

    let summary_text = if peers == 0 {
        format!("Synced local snapshot to {own_name} (no peer machines yet).")
    } else {
        format!("Synced {own_name} · {peers} peer(s): merged {added_samples} snapshots, {added_amp} AMP weeks.")
    };
    Ok(json!({
        "peersScanned": peers,
        "addedSamples": added_samples,
        "addedAmpReports": added_amp,
        "exportedFileName": own_name,
        "summaryText": summary_text,
    }))
}
