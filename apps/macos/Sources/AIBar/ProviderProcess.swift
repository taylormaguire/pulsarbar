import Darwin
import Foundation

enum ProviderProcess {
    /// The main app can inherit unrelated access tokens, loader overrides, shell hooks
    /// and provider endpoints. Start each read-only CLI with only its own environment.
    static func environment(inherited: [String: String] = ProcessInfo.processInfo.environment,
                            overrides: [String: String] = [:]) -> [String: String] {
        let names = ["LANG", "LC_ALL", "LC_CTYPE", "TZ", "TERM", "TMPDIR", "USER", "LOGNAME", "XDG_CONFIG_HOME", "XDG_DATA_HOME"]
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var result = inherited.filter { names.contains($0.key) }
        result["HOME"] = home
        result["NO_COLOR"] = "1"
        let candidates = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let trustedDirs = candidates.filter { isTrustedDirectory($0) }
        result["PATH"] = (trustedDirs.isEmpty ? ["/usr/bin", "/bin"] : trustedDirs).joined(separator: ":")
        for key in ["CODEX_HOME", "AMP_API_KEY", "ANTIGRAVITY_GEMINI_DIR", "AGY_CLI_FORCE_FILE_TOKEN_STORAGE"] {
            result[key] = overrides[key]
        }
        return result
    }

    private static func trustedStat(_ info: stat, isDirectory: Bool) -> Bool {
        let uid = info.st_uid
        guard uid == 0 || uid == geteuid() else { return false }
        let mode = info.st_mode
        guard (mode & 0o002) == 0 else { return false }
        // Homebrew permits the local macOS admin group (GID 80) to manage its bin directories.
        return (mode & 0o020) == 0 || (isDirectory && info.st_gid == 80)
    }

    private static func trustedAncestors(of url: URL) -> Bool {
        let components = url.pathComponents
        guard !components.isEmpty, components.first == "/", !components.contains("..") else { return false }
        var current = ""
        for component in components {
            let parent = current
            if component == "/" {
                current = "/"
            } else {
                current = current == "/" ? "/\(component)" : "\(current)/\(component)"
            }
            var linkInfo = stat()
            guard lstat(current, &linkInfo) == 0 else { return false }
            if (linkInfo.st_mode & S_IFMT) == S_IFLNK {
                // Only permit root-owned or user-owned symlinks; reject attacker-owned mid-path symlinks.
                guard linkInfo.st_uid == 0 || linkInfo.st_uid == geteuid() else { return false }
                if parent != "/" && linkInfo.st_uid != 0 && linkInfo.st_uid != geteuid() { return false }
            }
            var info = stat()
            guard stat(current, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFDIR,
                  trustedStat(info, isDirectory: true) else { return false }
        }
        return true
    }

    static func isTrustedDirectory(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let original = URL(fileURLWithPath: path)
        guard !original.pathComponents.contains("..") else { return false }
        let resolved = original.resolvingSymlinksInPath()
        return trustedAncestors(of: original) && trustedAncestors(of: resolved)
    }

    /// Homebrew and native installers use symlinks. Check all ancestor directories,
    /// the symlink owner, and the final executable, while retaining argv[0] for multi-call binaries.
    static func isTrustedExecutable(_ path: String) -> Bool {
        guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else { return false }
        let original = URL(fileURLWithPath: path)
        guard !original.pathComponents.contains("..") else { return false }
        var linkInfo = stat()
        guard lstat(original.path, &linkInfo) == 0 else { return false }
        if (linkInfo.st_mode & S_IFMT) == S_IFLNK {
            guard linkInfo.st_uid == 0 || linkInfo.st_uid == geteuid() else { return false }
        }
        let resolved = original.resolvingSymlinksInPath()
        guard isTrustedDirectory(original.deletingLastPathComponent().path),
              isTrustedDirectory(resolved.deletingLastPathComponent().path) else { return false }
        var fileInfo = stat()
        guard stat(resolved.path, &fileInfo) == 0,
              (fileInfo.st_mode & S_IFMT) == S_IFREG,
              (fileInfo.st_mode & 0o111) != 0,
              trustedStat(fileInfo, isDirectory: false) else { return false }
        return true
    }
}
