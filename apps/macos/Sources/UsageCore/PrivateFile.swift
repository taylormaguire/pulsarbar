import Darwin
import Foundation

/// Account metadata and usage summaries stay inside a private, user-owned directory.
/// Keep a directory descriptor for the whole operation so a path swap cannot redirect it.
public enum PrivateFile {
    /// Keep Swift's reference-date encoding, but reject nonsensical timestamps
    /// before countdowns or charting code can convert them to integers.
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { input in
            let seconds = try input.singleValueContainer().decode(Double.self)
            let date = Date(timeIntervalSinceReferenceDate: seconds)
            guard date >= .distantPast, date <= .distantFuture else { throw unsafePath }
            return date
        }
        return try decoder.decode(type, from: data)
    }

    private static var unsafePath: UsageError {
        .unavailable("PULSARBAR could not safely open its local data. Check the file type, owner and permissions.")
    }

    private static func validFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    /// Reject user-controlled symlinks along existing ancestor components while permitting
    /// root-owned top-level macOS system links such as /var -> private/var.
    private static func validateAncestors(_ url: URL) throws {
        guard url.isFileURL else { throw unsafePath }
        let components = url.pathComponents
        guard !components.contains("..") else { throw unsafePath }
        var current = ""
        for component in components {
            if component == "/" {
                current = "/"
                continue
            }
            let parent = current
            current = current == "/" ? "/\(component)" : "\(current)/\(component)"
            var info = stat()
            if lstat(current, &info) == 0 {
                let kind = info.st_mode & S_IFMT
                if kind == S_IFLNK {
                    guard parent == "/", info.st_uid == 0 else { throw unsafePath }
                } else if kind != S_IFDIR {
                    throw unsafePath
                }
            } else if errno != ENOENT {
                throw unsafePath
            }
        }
    }

    private static func openDirectory(_ url: URL, create: Bool) throws -> Int32? {
        try validateAncestors(url)
        if create {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if !create && errno == ENOENT { return nil }
            throw unsafePath
        }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), (info.st_mode & 0o022) == 0 else {
            close(fd)
            throw unsafePath
        }
        return fd
    }

    /// Only for dedicated app directories, never a shared parent such as /tmp.
    public static func prepareDirectory(_ url: URL) throws {
        guard let fd = try openDirectory(url, create: true) else { throw unsafePath }
        defer { close(fd) }
        guard fchmod(fd, 0o700) == 0 else { throw unsafePath }
    }

    public static func read(_ url: URL, limit: Int) throws -> Data? {
        guard url.isFileURL else { throw unsafePath }
        let name = url.lastPathComponent
        guard validFileName(name) else { throw unsafePath }
        let parent = url.deletingLastPathComponent()
        guard let dir = try openDirectory(parent, create: false) else { return nil }
        defer { close(dir) }
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw unsafePath }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_nlink == 1, info.st_uid == geteuid(),
              (info.st_mode & 0o022) == 0, info.st_size <= limit else { throw unsafePath }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw unsafePath }
        return data
    }

    public static func write(_ data: Data, to url: URL, limit: Int, executable: Bool = false) throws {
        guard url.isFileURL, data.count <= limit else { throw unsafePath }
        let name = url.lastPathComponent
        guard validFileName(name) else { throw unsafePath }
        guard let dir = try openDirectory(url.deletingLastPathComponent(), create: true) else { throw unsafePath }
        defer { close(dir) }
        var existing = stat()
        if fstatat(dir, name, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            guard (existing.st_mode & S_IFMT) == S_IFREG, existing.st_nlink == 1,
                  existing.st_uid == geteuid(), (existing.st_mode & 0o022) == 0 else { throw unsafePath }
        } else if errno != ENOENT { throw unsafePath }

        let temporary = ".pulsarbar-\(UUID().uuidString)"
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw unsafePath }
        defer { unlinkat(dir, temporary, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        guard fchmod(fd, executable ? 0o700 : 0o600) == 0, fsync(fd) == 0 else { throw unsafePath }
        try file.close()
        guard renameat(dir, temporary, dir, name) == 0 else { throw unsafePath }
    }

    /// Atomically writes a user-initiated export (CSV, JSON, ICS) to a chosen destination with
    /// `0600` permissions and `O_CREAT | O_EXCL | O_NOFOLLOW`, refusing symlink overwrites.
    public static func writeExport(_ data: Data, to url: URL, limit: Int = 64 * 1024 * 1024) throws {
        guard url.isFileURL, data.count <= limit else { throw unsafePath }
        let name = url.lastPathComponent
        guard validFileName(name) else { throw unsafePath }
        let parent = url.deletingLastPathComponent()
        let dir = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw unsafePath }
        defer { close(dir) }
        var existing = stat()
        if fstatat(dir, name, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            guard (existing.st_mode & S_IFMT) == S_IFREG, existing.st_nlink == 1,
                  existing.st_uid == geteuid() else { throw unsafePath }
        } else if errno != ENOENT {
            throw unsafePath
        }
        let temporary = ".pulsarbar-export-\(UUID().uuidString)"
        let fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw unsafePath }
        defer { unlinkat(dir, temporary, 0) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        guard fchmod(fd, 0o600) == 0, fsync(fd) == 0 else { throw unsafePath }
        try file.close()
        guard renameat(dir, temporary, dir, name) == 0 else { throw unsafePath }
    }
}
