use serde_json::{json, Value};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    process::Stdio,
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    process::{Child, ChildStdin, ChildStdout, Command},
};
const LIMIT: usize = 4_000_000;

// Never discover a program relative to a project or to the launcher's working directory.
#[allow(clippy::needless_bool)]
fn safe_absolute(path: &Path) -> bool {
    if !path.is_absolute()
        || path
            .components()
            .any(|part| part == std::path::Component::ParentDir)
    {
        return false;
    }
    #[cfg(windows)]
    {
        use std::path::{Component, Prefix};
        if !matches!(path.components().next(), Some(Component::Prefix(p)) if matches!(p.kind(), Prefix::Disk(_)))
        {
            return false;
        }
    }
    true
}

#[allow(clippy::needless_bool)]
fn safe_resolved(path: &Path) -> bool {
    if !path.is_absolute()
        || path
            .components()
            .any(|part| part == std::path::Component::ParentDir)
    {
        return false;
    }
    #[cfg(windows)]
    {
        use std::path::{Component, Prefix};
        if !matches!(
            path.components().next(),
            Some(Component::Prefix(p)) if matches!(p.kind(), Prefix::Disk(_) | Prefix::VerbatimDisk(_))
        ) {
            return false;
        }
    }
    true
}

#[cfg(unix)]
fn trusted_owner(metadata: &std::fs::Metadata, allow_macos_admin_dir: bool) -> bool {
    use std::os::unix::fs::MetadataExt;
    // SAFETY: geteuid takes no arguments and cannot fail.
    let current = unsafe { libc::geteuid() };
    let mode = metadata.mode();
    // Homebrew uses the macOS admin group for its shared installation directories.
    (metadata.uid() == current || metadata.uid() == 0)
        && mode & 0o002 == 0
        && (mode & 0o020 == 0
            || (allow_macos_admin_dir && cfg!(target_os = "macos") && metadata.gid() == 80))
}

#[cfg(windows)]
fn windows_trusted_acl(path: &Path, is_root_dir: bool) -> bool {
    use std::{ffi::c_void, os::windows::ffi::OsStrExt, ptr};
    use windows_sys::Win32::{
        Foundation::{CloseHandle, LocalFree, HANDLE, HLOCAL, INVALID_HANDLE_VALUE},
        Security::{
            Authorization::{ConvertStringSidToSidW, GetNamedSecurityInfoW, SE_FILE_OBJECT},
            EqualSid, GetAce, GetSecurityDescriptorDacl, GetTokenInformation, IsWellKnownSid,
            TokenUser, WinBuiltinAdministratorsSid, WinCreatorOwnerSid, WinLocalSystemSid,
            ACCESS_ALLOWED_ACE, ACL, DACL_SECURITY_INFORMATION, INHERIT_ONLY_ACE,
            OWNER_SECURITY_INFORMATION, PSID, TOKEN_QUERY, TOKEN_USER,
        },
        Storage::FileSystem::{
            DELETE, FILE_APPEND_DATA, FILE_DELETE_CHILD, FILE_WRITE_DATA, WRITE_DAC, WRITE_OWNER,
        },
        System::Threading::{GetCurrentProcess, OpenProcessToken},
    };
    const GENERIC_WRITE: u32 = 0x4000_0000;
    const GENERIC_ALL: u32 = 0x1000_0000;
    const ACCESS_ALLOWED_ACE_TYPE: u8 = 0;
    const ACCESS_DENIED_ACE_TYPE: u8 = 1;
    const ACCESS_DENIED_OBJECT_ACE_TYPE: u8 = 6;
    const ACCESS_DENIED_CALLBACK_ACE_TYPE: u8 = 10;
    const ACCESS_DENIED_CALLBACK_OBJECT_ACE_TYPE: u8 = 12;

    let wide: Vec<u16> = path
        .as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect();
    let mut owner: PSID = ptr::null_mut();
    let mut dacl: *mut ACL = ptr::null_mut();
    let mut sd: *mut c_void = ptr::null_mut();
    let status = unsafe {
        GetNamedSecurityInfoW(
            wide.as_ptr(),
            SE_FILE_OBJECT,
            OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
            &mut owner,
            ptr::null_mut(),
            &mut dacl,
            ptr::null_mut(),
            &mut sd,
        )
    };
    if status != 0 || sd.is_null() {
        return false;
    }
    struct Guard(*mut c_void);
    impl Drop for Guard {
        fn drop(&mut self) {
            if !self.0.is_null() {
                unsafe {
                    LocalFree(self.0 as HLOCAL);
                }
            }
        }
    }
    let _sd_guard = Guard(sd);

    let mut token: HANDLE = INVALID_HANDLE_VALUE;
    if unsafe { OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) } == 0
        || token.is_null()
        || token == INVALID_HANDLE_VALUE
    {
        return false;
    }
    struct HandleGuard(HANDLE);
    impl Drop for HandleGuard {
        fn drop(&mut self) {
            unsafe {
                CloseHandle(self.0);
            }
        }
    }
    let _tok_guard = HandleGuard(token);

    let mut needed = 0u32;
    unsafe { GetTokenInformation(token, TokenUser, ptr::null_mut(), 0, &mut needed) };
    let min_size = std::mem::size_of::<TOKEN_USER>();
    if (needed as usize) < min_size {
        return false;
    }
    let words = (needed as usize).div_ceil(std::mem::size_of::<usize>());
    let mut token_buf = vec![0usize; words];
    let buf_bytes = (words * std::mem::size_of::<usize>()) as u32;
    if unsafe {
        GetTokenInformation(
            token,
            TokenUser,
            token_buf.as_mut_ptr() as *mut c_void,
            buf_bytes,
            &mut needed,
        )
    } == 0
        || (needed as usize) < min_size
    {
        return false;
    }
    // SAFETY: token_buf is usize-aligned (>= align_of::<TOKEN_USER>()) and at least size_of::<TOKEN_USER>() bytes.
    let user_sid = unsafe { (*(token_buf.as_ptr() as *const TOKEN_USER)).User.Sid };
    if user_sid.is_null() {
        return false;
    }

    let ti_str: Vec<u16> = "S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464"
        .encode_utf16()
        .chain(std::iter::once(0))
        .collect();
    let mut ti_sid: PSID = ptr::null_mut();
    let _ti_guard = if unsafe { ConvertStringSidToSidW(ti_str.as_ptr(), &mut ti_sid) } != 0 {
        Guard(ti_sid)
    } else {
        ti_sid = ptr::null_mut();
        Guard(ptr::null_mut())
    };

    let is_trusted_sid = |sid: PSID| -> bool {
        if sid.is_null() {
            return false;
        }
        unsafe {
            EqualSid(sid, user_sid) != 0
                || IsWellKnownSid(sid, WinLocalSystemSid) != 0
                || IsWellKnownSid(sid, WinBuiltinAdministratorsSid) != 0
                || IsWellKnownSid(sid, WinCreatorOwnerSid) != 0
                || (!ti_sid.is_null() && EqualSid(sid, ti_sid) != 0)
        }
    };

    if !is_trusted_sid(owner) {
        return false;
    }

    let mut dacl_present = 0;
    let mut dacl_defaulted = 0;
    let mut acl_ptr: *mut ACL = ptr::null_mut();
    if unsafe {
        GetSecurityDescriptorDacl(sd, &mut dacl_present, &mut acl_ptr, &mut dacl_defaulted)
    } == 0
        || dacl_present == 0
        || acl_ptr.is_null()
    {
        return false;
    }

    let write_mask = if is_root_dir {
        FILE_WRITE_DATA | FILE_DELETE_CHILD | WRITE_DAC | WRITE_OWNER | GENERIC_WRITE | GENERIC_ALL
    } else {
        FILE_WRITE_DATA
            | FILE_APPEND_DATA
            | FILE_DELETE_CHILD
            | DELETE
            | WRITE_DAC
            | WRITE_OWNER
            | GENERIC_WRITE
            | GENERIC_ALL
    };

    let count = unsafe { (*acl_ptr).AceCount };
    for i in 0..count {
        let mut ace_ptr: *mut c_void = ptr::null_mut();
        if unsafe { GetAce(acl_ptr, i as u32, &mut ace_ptr) } == 0 || ace_ptr.is_null() {
            return false;
        }
        let header = unsafe { &*(ace_ptr as *const windows_sys::Win32::Security::ACE_HEADER) };
        if (header.AceFlags as u32 & INHERIT_ONLY_ACE) != 0 {
            continue;
        }
        match header.AceType {
            ACCESS_DENIED_ACE_TYPE
            | ACCESS_DENIED_OBJECT_ACE_TYPE
            | ACCESS_DENIED_CALLBACK_ACE_TYPE
            | ACCESS_DENIED_CALLBACK_OBJECT_ACE_TYPE => continue,
            ACCESS_ALLOWED_ACE_TYPE => {
                let ace = unsafe { &*(ace_ptr as *const ACCESS_ALLOWED_ACE) };
                if (ace.Mask & write_mask) != 0 {
                    let sid = &ace.SidStart as *const u32 as PSID;
                    if !is_trusted_sid(sid) {
                        return false;
                    }
                }
            }
            // Fail closed on object, compound, callback, or unknown allow ACE types.
            _ => return false,
        }
    }
    true
}

fn trusted_directory(path: &Path) -> bool {
    if !safe_absolute(path) || !path.is_dir() {
        return false;
    }
    let Ok(resolved) = path.canonicalize() else {
        return false;
    };
    if !safe_resolved(&resolved) || !resolved.is_dir() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        // SAFETY: geteuid takes no arguments and cannot fail.
        let current = unsafe { libc::geteuid() };
        let ancestor_ok = |p: &Path| {
            let Ok(sym) = p.symlink_metadata() else {
                return false;
            };
            if sym.file_type().is_symlink() {
                if sym.uid() != current && sym.uid() != 0 {
                    return false;
                }
            } else if !trusted_owner(&sym, true) {
                return false;
            }
            p.metadata().is_ok_and(|m| trusted_owner(&m, true))
        };
        path.ancestors().all(ancestor_ok) && resolved.ancestors().all(ancestor_ok)
    }
    #[cfg(windows)]
    {
        path.ancestors()
            .all(|p| windows_trusted_acl(p, p.parent().is_none()))
            && resolved
                .ancestors()
                .all(|p| windows_trusted_acl(p, p.parent().is_none()))
    }
    #[cfg(not(any(unix, windows)))]
    false
}

fn trusted_program(path: &Path) -> bool {
    if !safe_absolute(path) || !path.parent().is_some_and(trusted_directory) || !path.is_file() {
        return false;
    }
    let Ok(resolved) = path.canonicalize() else {
        return false;
    };
    if !safe_resolved(&resolved) || !resolved.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        // SAFETY: geteuid takes no arguments and cannot fail.
        let current = unsafe { libc::geteuid() };
        let link_ok = path.symlink_metadata().is_ok_and(|m| {
            !m.file_type().is_symlink() || m.uid() == current || m.uid() == 0
        });
        link_ok
            && resolved.parent().is_some_and(trusted_directory)
            && resolved
                .symlink_metadata()
                .is_ok_and(|m| m.is_file() && m.mode() & 0o111 != 0 && trusted_owner(&m, false))
    }
    #[cfg(windows)]
    {
        let valid_ext = |p: &Path| {
            p.extension()
                .is_some_and(|s| s.eq_ignore_ascii_case("exe") || s.eq_ignore_ascii_case("cmd"))
        };
        valid_ext(path)
            && valid_ext(&resolved)
            && resolved
                .parent()
                .is_some_and(|dir| dir.ancestors().all(|p| windows_trusted_acl(p, p.parent().is_none())))
            && windows_trusted_acl(&resolved, false)
    }
    #[cfg(not(any(unix, windows)))]
    false
}

/// Resolve an OS-provided utility (`curl`, `notify-send`, `osascript`, `powershell`, `reg`)
/// strictly from trusted OS system directories, never from user-writable tool directories.
pub fn system_executable(tool: &str) -> Result<PathBuf, String> {
    if tool.is_empty()
        || !tool
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
    {
        return Err("Invalid system tool name.".into());
    }
    #[cfg(unix)]
    {
        let system_dirs = [
            PathBuf::from("/usr/bin"),
            PathBuf::from("/bin"),
            PathBuf::from("/usr/sbin"),
        ];
        for dir in system_dirs {
            let candidate = dir.join(tool);
            if trusted_program(&candidate) {
                return Ok(candidate);
            }
        }
        Err(format!("Trusted system utility {tool} was not found."))
    }
    #[cfg(windows)]
    {
        let sys_root = std::env::var_os("SystemRoot")
            .map(PathBuf::from)
            .filter(|p| safe_absolute(p) && trusted_directory(p))
            .unwrap_or_else(|| PathBuf::from("C:\\Windows"));
        let exe_name = format!("{tool}.exe");
        let system_dirs = [
            sys_root.join("System32"),
            sys_root
                .join("System32")
                .join("WindowsPowerShell")
                .join("v1.0"),
        ];
        for dir in system_dirs {
            let candidate = dir.join(&exe_name);
            if candidate
                .extension()
                .is_some_and(|e| e.eq_ignore_ascii_case("exe"))
                && trusted_program(&candidate)
            {
                return Ok(candidate);
            }
        }
        Err(format!("Trusted system utility {tool}.exe was not found."))
    }
    #[cfg(not(any(unix, windows)))]
    {
        Err(format!("System utility {tool} is not supported on this platform."))
    }
}

/// Open an existing user-owned regular file safely without following symlinks, blocking on FIFOs,
/// or accepting reparse points on Windows.
pub fn safe_open_readonly(path: &Path, max_bytes: Option<u64>) -> Option<(std::fs::File, u64)> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
        let file = std::fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC)
            .open(path)
            .ok()?;
        let meta = file.metadata().ok()?;
        // SAFETY: geteuid takes no arguments and cannot fail.
        let euid = unsafe { libc::geteuid() };
        if !meta.is_file() || meta.uid() != euid || meta.len() == 0 {
            return None;
        }
        if let Some(cap) = max_bytes {
            if meta.len() > cap {
                return None;
            }
        }
        Some((file, meta.len()))
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
        let pre = std::fs::symlink_metadata(path).ok()?;
        if (pre.file_attributes() & 0x400) != 0 || !pre.is_file() || pre.len() == 0 {
            return None;
        }
        let file = std::fs::OpenOptions::new()
            .read(true)
            .custom_flags(0x0020_0000) // FILE_FLAG_OPEN_REPARSE_POINT
            .open(path)
            .ok()?;
        let meta = file.metadata().ok()?;
        if (meta.file_attributes() & 0x400) != 0 || !meta.is_file() || meta.len() == 0 {
            return None;
        }
        if let Some(cap) = max_bytes {
            if meta.len() > cap {
                return None;
            }
        }
        Some((file, meta.len()))
    }
    #[cfg(not(any(unix, windows)))]
    {
        let meta = std::fs::symlink_metadata(path).ok()?;
        if meta.file_type().is_symlink() || !meta.is_file() || meta.len() == 0 {
            return None;
        }
        if let Some(cap) = max_bytes {
            if meta.len() > cap {
                return None;
            }
        }
        Some((std::fs::File::open(path).ok()?, meta.len()))
    }
}

fn standard_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Some(home) = dirs::home_dir() {
        dirs.push(home.join(".local/bin"));
        dirs.push(home.join(".amp/bin"));
        dirs.push(home.join("AppData/Roaming/npm"));
    }
    dirs.push(PathBuf::from("/opt/homebrew/bin"));
    dirs.push(PathBuf::from("/usr/local/bin"));
    dirs
}

fn trusted_path() -> Vec<PathBuf> {
    let mut paths = Vec::new();
    if let Some(path) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&path) {
            if trusted_directory(&dir) && !paths.contains(&dir) {
                paths.push(dir);
            }
        }
    }
    for dir in standard_dirs() {
        if trusted_directory(&dir) && !paths.contains(&dir) {
            paths.push(dir);
        }
    }
    paths
}

pub fn executable(service: &str, configured: Option<&str>) -> Result<PathBuf, String> {
    if service.is_empty()
        || !service
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
    {
        return Err("Invalid provider executable name.".into());
    }
    let names = if cfg!(windows) {
        vec![format!("{service}.exe"), format!("{service}.cmd")]
    } else {
        vec![service.to_string()]
    };
    if let Some(path) = configured {
        let path = PathBuf::from(path);
        if path
            .file_name()
            .is_some_and(|file| names.iter().any(|n| file.eq_ignore_ascii_case(n.as_str())))
            && trusted_program(&path)
        {
            return Ok(path);
        }
        // Falling back to PATH here could hand a saved AMP token to a different program.
        return Err(format!("Select a trusted {service} executable in Settings. The configured path is missing or unsafe."));
    }
    let home = dirs::home_dir().ok_or("Home directory unavailable")?;
    let mut dirs = vec![
        home.join(".local/bin"),
        home.join(".amp/bin"),
        home.join("AppData/Roaming/npm"),
        PathBuf::from("/opt/homebrew/bin"),
        PathBuf::from("/usr/local/bin"),
    ];
    dirs.extend(trusted_path());
    for dir in dirs {
        for name in &names {
            let path = dir.join(name);
            if trusted_program(&path) {
                return Ok(path);
            }
        }
    }
    Err(format!("{service} CLI was not found. Install it and sign in, or choose its executable in Settings."))
}

// Keep locale, TLS, desktop session and keyring access. Do not forward the
// invoking shell's secrets, loader overrides or interpreter startup scripts.
pub fn child_environment() -> Vec<(std::ffi::OsString, std::ffi::OsString)> {
    let mut values = Vec::new();
    for name in [
        "HOME",
        "USER",
        "LOGNAME",
        "USERPROFILE",
        "HOMEDRIVE",
        "HOMEPATH",
        "SYSTEMROOT",
        "WINDIR",
        "APPDATA",
        "LOCALAPPDATA",
        "PROGRAMDATA",
        "PROGRAMFILES",
        "PROGRAMFILES(X86)",
        "TEMP",
        "TMP",
        "TMPDIR",
        "LANG",
        "LC_ALL",
        "LC_CTYPE",
        "LC_TIME",
        "TZ",
        "TERM",
        "XDG_CONFIG_HOME",
        "XDG_DATA_HOME",
        "XDG_STATE_HOME",
        "XDG_CACHE_HOME",
        "XDG_RUNTIME_DIR",
        "DBUS_SESSION_BUS_ADDRESS",
        "DISPLAY",
        "WAYLAND_DISPLAY",
        "XAUTHORITY",
        "XDG_CURRENT_DESKTOP",
        "SSL_CERT_FILE",
        "SSL_CERT_DIR",
        "NODE_EXTRA_CA_CERTS",
        "HTTPS_PROXY",
        "HTTP_PROXY",
        "NO_PROXY",
        "https_proxy",
        "http_proxy",
        "no_proxy",
    ] {
        if let Some(value) = std::env::var_os(name) {
            values.push((name.into(), value));
        }
    }
    if let Ok(path) = std::env::join_paths(trusted_path()) {
        values.push(("PATH".into(), path));
    }
    #[cfg(windows)]
    {
        values.push(("PATHEXT".into(), ".COM;.EXE;.BAT;.CMD".into()));
        values.push(("NoDefaultCurrentDirectoryInExePath".into(), "1".into()));
    }
    values
}

#[cfg(windows)]
pub fn windows_command(file: &Path, args: &[String]) -> Result<std::process::Command, String> {
    use std::os::windows::process::CommandExt;
    if !trusted_program(file) {
        return Err("Unsafe executable path.".into());
    }
    if file
        .extension()
        .is_some_and(|e| e.eq_ignore_ascii_case("cmd"))
    {
        let path = file.to_str().ok_or("Invalid provider launcher path.")?;
        if path.chars().any(|c| "&|<>^%!\r\n\"".contains(c))
            || args.iter().any(|s| {
                !s.chars()
                    .all(|c| c.is_ascii_alphanumeric() || "-/:.".contains(c))
            })
        {
            return Err(
                "Select the provider .exe executable instead of this shell launcher.".into(),
            );
        }
        let shell =
            PathBuf::from(std::env::var_os("SystemRoot").ok_or("Missing Windows system path.")?)
                .join("System32")
                .join("cmd.exe");
        if !trusted_program(&shell) {
            return Err("Invalid Windows system path.".into());
        }
        let mut command = std::process::Command::new(shell);
        command.raw_arg(format!(
            "/d /v:off /s /c \"\"{}\" {}\"",
            path,
            args.join(" ")
        ));
        return Ok(command);
    }
    let mut command = std::process::Command::new(file);
    command.args(args);
    Ok(command)
}
pub fn command(
    file: &Path,
    args: &[String],
    env: &HashMap<String, String>,
) -> Result<Command, String> {
    #[cfg(unix)]
    if !trusted_program(file) {
        return Err("Unsafe executable path.".into());
    }
    #[cfg(windows)]
    let mut cmd = {
        use std::os::windows::process::CommandExt;
        let mut cmd = Command::from(windows_command(file, args)?);
        cmd.as_std_mut().creation_flags(0x08000000);
        cmd
    };
    #[cfg(not(windows))]
    let mut cmd = {
        let mut cmd = Command::new(file);
        cmd.args(args);
        cmd
    };
    cmd.env_clear()
        .envs(child_environment())
        .env("NO_COLOR", "1")
        .envs(env)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .kill_on_drop(true);
    if let Some(home) = dirs::home_dir() {
        cmd.current_dir(home);
    }
    Ok(cmd)
}
pub async fn run(
    file: &Path,
    args: &[String],
    env: &HashMap<String, String>,
) -> Result<String, String> {
    let mut child = command(file, args, env)?
        .spawn()
        .map_err(|e| format!("Could not start the provider CLI: {}", e.kind()))?;
    drop(child.stdin.take());
    let stdout = child.stdout.take().ok_or("Provider output unavailable")?;
    let result = tokio::time::timeout(Duration::from_secs(40), async {
        let mut data = vec![];
        stdout
            .take((LIMIT + 1) as u64)
            .read_to_end(&mut data)
            .await
            .map_err(|_| "Could not read provider output")?;
        if data.len() > LIMIT {
            let _ = child.kill().await;
            return Err("Provider returned too much data.".to_string());
        }
        let status = child.wait().await.map_err(|_| "Provider did not finish")?;
        if !status.success() {
            return Err(
                "Usage command failed. Check the provider CLI sign-in, then refresh.".into(),
            );
        }
        String::from_utf8(data).map_err(|_| "Provider returned invalid text.".into())
    })
    .await;
    match result {
        Ok(value) => value,
        Err(_) => {
            let _ = child.kill().await;
            Err("Usage request timed out. Check the CLI sign-in.".into())
        }
    }
}
async fn line(reader: &mut BufReader<ChildStdout>) -> Result<String, String> {
    let mut data = vec![];
    loop {
        let buf = reader.fill_buf().await.map_err(|_| "Codex disconnected")?;
        if buf.is_empty() {
            return Err("Codex disconnected.".into());
        }
        let n = buf
            .iter()
            .position(|b| *b == b'\n')
            .map(|i| i + 1)
            .unwrap_or(buf.len());
        if data.len() + n > LIMIT {
            return Err("Codex returned too much data.".into());
        }
        let complete = buf[n - 1] == b'\n';
        data.extend_from_slice(&buf[..n]);
        reader.consume(n);
        if complete {
            break;
        }
    }
    String::from_utf8(data).map_err(|_| "Codex returned invalid JSON text.".into())
}
pub struct Rpc {
    child: Child,
    input: ChildStdin,
    output: BufReader<ChildStdout>,
    next: u64,
}
pub fn ensure_private_dir(home: &Path) -> Result<(), String> {
    if !safe_absolute(home) {
        return Err("Unsafe Codex profile path.".into());
    }
    if let Ok(meta) = home.symlink_metadata() {
        #[cfg(windows)]
        let linked = {
            use std::os::windows::fs::MetadataExt;
            meta.file_attributes() & 0x400 != 0
        };
        #[cfg(not(windows))]
        let linked = meta.is_symlink();
        if linked || !meta.is_dir() {
            return Err("Unsafe Codex profile path.".into());
        }
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        let mut cursor = PathBuf::new();
        for component in home.components() {
            cursor.push(component);
            if let Ok(meta) = cursor.symlink_metadata() {
                let root_os_link =
                    meta.is_symlink() && meta.uid() == 0 && cursor.parent() == Some(Path::new("/"));
                if !root_os_link && (meta.is_symlink() || !meta.is_dir()) {
                    return Err("Unsafe Codex profile path.".into());
                }
            }
        }
    }
    let mut builder = std::fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder
        .create(home)
        .map_err(|_| "Could not create Codex profile")?;
    #[cfg(unix)]
    {
        use std::{ffi::CString, os::unix::ffi::OsStrExt};
        let raw = CString::new(home.as_os_str().as_bytes())
            .map_err(|_| "Invalid Codex profile path.")?;
        let fd = unsafe {
            libc::open(
                raw.as_ptr(),
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            )
        };
        if fd < 0 {
            return Err("Unsafe Codex profile owner or type.".into());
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
            return Err("Could not verify Codex profile.".into());
        }
        let euid = unsafe { libc::geteuid() };
        if (stat.st_mode & libc::S_IFMT) != libc::S_IFDIR || stat.st_uid != euid {
            return Err("Unsafe Codex profile owner or type.".into());
        }
        if (stat.st_mode & 0o777) != 0o700 && unsafe { libc::fchmod(fd, 0o700) } != 0 {
            return Err("Could not secure Codex profile.".into());
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        let meta = home
            .symlink_metadata()
            .map_err(|_| "Could not verify Codex profile")?;
        if meta.file_attributes() & 0x400 != 0 || !meta.is_dir() || !windows_trusted_acl(home, false) {
            return Err("Unsafe Codex profile type or permissions.".into());
        }
    }
    Ok(())
}

impl Rpc {
    pub async fn start(file: &Path, home: Option<&Path>) -> Result<Self, String> {
        let mut env = HashMap::new();
        if let Some(home) = home {
            ensure_private_dir(home)?;
            env.insert("CODEX_HOME".into(), home.to_string_lossy().to_string());
        }
        let mut child = command(file, &["app-server".into()], &env)?
            .spawn()
            .map_err(|_| "Could not start Codex")?;
        let input = child.stdin.take().ok_or("Codex input unavailable")?;
        let output = BufReader::new(child.stdout.take().ok_or("Codex output unavailable")?);
        let mut client = Self {
            child,
            input,
            output,
            next: 0,
        };
        client
            .call(
                "initialize",
                json!({"clientInfo":{"name":"ai_bar_tauri","title":"PULSARBAR","version":env!("CARGO_PKG_VERSION")}}),
            )
            .await?;
        client
            .input
            .write_all(b"{\"method\":\"initialized\",\"params\":{}}\n")
            .await
            .map_err(|_| "Codex initialization failed")?;
        Ok(client)
    }
    pub fn live(&mut self) -> bool {
        self.child.try_wait().map(|s| s.is_none()).unwrap_or(false)
    }
    pub async fn call(&mut self, method: &str, params: Value) -> Result<Value, String> {
        self.next += 1;
        let id = self.next;
        let text = serde_json::to_string(&json!({"id":id,"method":method,"params":params}))
            .map_err(|e| e.to_string())?
            + "\n";
        let outcome = tokio::time::timeout(Duration::from_secs(20), async {
            self.input
                .write_all(text.as_bytes())
                .await
                .map_err(|_| "Codex disconnected".to_string())?;
            loop {
                let text = line(&mut self.output).await?;
                let Ok(value) = serde_json::from_str::<Value>(&text) else {
                    continue;
                };
                if value["id"] != id {
                    continue;
                }
                if !value["error"].is_null() {
                    // Provider diagnostics can contain sensitive URLs or credentials.
                    return Ok(Err(
                        "Codex request failed. Check your sign-in and refresh.".into(),
                    ));
                }
                return Ok(Ok(value["result"].clone()));
            }
        })
        .await;
        match outcome {
            Ok(Ok(response)) => response,
            Ok(Err(transport_err)) => {
                self.stop().await;
                Err(transport_err)
            }
            Err(_) => {
                self.stop().await;
                Err("Codex request timed out.".into())
            }
        }
    }
    pub async fn stop(&mut self) {
        let _ = self.child.kill().await;
    }
}
