import Darwin
import Foundation
import UsageCore

@MainActor
final class CodexClient {
    private static let lineLimit = 4_000_000
    private var process: Process?
    private var input: FileHandle?
    private var nextID = 0
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var deadlines: [Int: Task<Void, Never>] = [:]
    private var initialized = false
    private var initializingTask: Task<Void, Error>?
    private let accountHome: URL?
    private let executableOverride: String?
    var onLoginComplete: (() -> Void)?
    init(accountHome: URL? = nil, executablePath: String? = nil) {
        self.accountHome = accountHome
        self.executableOverride = executablePath
    }

    deinit {
        initializingTask?.cancel()
        for task in deadlines.values { task.cancel() }
        process?.terminationHandler = nil
        if process?.isRunning == true { process?.terminate() }
        try? input?.close()
    }

    static var executablePath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = ["\(home)/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex", "/Applications/Codex.app/Contents/Resources/codex"]
        return candidates.first { ProviderProcess.isTrustedExecutable($0) }
    }

    func fetch() async throws -> UsageSnapshot {
        try await initializeIfNeeded()
        return try CodexUsage.decode(await request("account/rateLimits/read", params: [:]))
    }

    private func initializeIfNeeded() async throws {
        if initialized, process?.isRunning == true { return }
        if let active = initializingTask {
            try await active.value
            return
        }
        let task = Task { @MainActor in
            defer { initializingTask = nil }
            try start()
            _ = try await request("initialize", params: ["clientInfo": ["name": "ai_bar", "title": "PULSARBAR", "version": "0.6.2"]])
            try send(["method": "initialized", "params": [:]])
            initialized = true
        }
        initializingTask = task
        try await task.value
    }

    func accountEmail() async throws -> String? {
        try await initializeIfNeeded()
        let data = try await request("account/read", params: ["refreshToken": false])
        let value = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (value?["account"] as? [String: Any])?["email"] as? String
    }

    func loginURL() async throws -> URL {
        try await initializeIfNeeded()
        let data = try await request("account/login/start", params: ["type": "chatgpt"])
        let value = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let text = value?["authUrl"] as? String, let url = URL(string: text), ProviderSecurity.allowsSignIn(url, for: .codex) else {
            throw UsageError.unavailable("Codex did not return a sign-in URL.")
        }
        return url
    }

    private func start() throws {
        stop(cancelInit: false)
        let resolvedPath: String?
        if let executableOverride {
            resolvedPath = ProviderProcess.isTrustedExecutable(executableOverride) ? executableOverride : nil
        } else {
            resolvedPath = Self.executablePath
        }
        guard let path = resolvedPath else {
            throw UsageError.unavailable("Codex CLI was not found. Install it and run codex login in Terminal.")
        }
        let task = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = ["app-server"]
        task.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        task.standardInput = stdin
        task.standardOutput = stdout
        task.standardError = FileHandle.nullDevice
        if let accountHome { try AccountRegistryFile.prepareProfile(accountHome) }
        task.environment = ProviderProcess.environment(overrides: accountHome.map { ["CODEX_HOME": $0.path] } ?? [:])
        process = task
        input = stdin.fileHandleForWriting

        task.terminationHandler = { [weak self] ended in
            Task { @MainActor in
                guard self?.process === ended else { return }
                self?.stop()
            }
        }
        do { try task.run() } catch {
            try? stdout.fileHandleForReading.close()
            try? stdout.fileHandleForWriting.close()
            try? stdin.fileHandleForReading.close()
            stop()
            throw UsageError.unavailable("Could not start Codex. Check the CLI installation and try again.")
        }
        try? stdin.fileHandleForReading.close()
        try? stdout.fileHandleForWriting.close()

        let reader = stdout.fileHandleForReading
        let limit = Self.lineLimit
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak task] in
            defer { try? reader.close() }
            let fd = reader.fileDescriptor
            var chunkBuffer = [UInt8](repeating: 0, count: 65_536)
            var buffer = Data()
            while true {
                let count = chunkBuffer.withUnsafeMutableBytes { raw -> ssize_t in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.read(fd, base, raw.count)
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    break
                }
                if count == 0 { break }
                if count > limit - buffer.count {
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let task, self?.process === task else { return }
                            self?.stop(message: "Codex returned too much data. Check the CLI installation.")
                        }
                    }
                    return
                }
                buffer.append(contentsOf: chunkBuffer[..<count])
                var lines: [Data] = []
                while let newline = buffer.firstIndex(of: 10) {
                    lines.append(Data(buffer[buffer.startIndex..<newline]))
                    buffer.removeSubrange(buffer.startIndex...newline)
                }
                if !lines.isEmpty {
                    let batch = lines
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let task, self?.process === task else { return }
                            for line in batch {
                                self?.handleLine(line)
                            }
                        }
                    }
                }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let task, self?.process === task else { return }
                    self?.stop()
                }
            }
        }
    }

    private func request(_ method: String, params: [String: Any]) async throws -> Data {
        nextID += 1
        let id = nextID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation
                deadlines[id] = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(20)) } catch { return }
                    guard self?.pending[id] != nil else { return }
                    self?.stop(message: "Codex took too long to respond. Try refreshing.")
                }
                do { try send(["id": id, "method": method, "params": params]) } catch {
                    complete(id, result: .failure(error))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.complete(id, result: .failure(CancellationError()))
            }
        }
    }

    private func send(_ message: [String: Any]) throws {
        guard let input, process?.isRunning == true else {
            throw UsageError.unavailable("Codex is disconnected. Try refreshing.")
        }
        var data = try JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])
        data.append(10)
        try input.write(contentsOf: data)
    }

    private func handleLine(_ line: Data) {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if message["method"] as? String == "account/login/completed" {
            onLoginComplete?()
            return
        }
        guard let id = message["id"] as? Int else { return }
        if let result = message["result"], JSONSerialization.isValidJSONObject(result), let data = try? JSONSerialization.data(withJSONObject: result) {
            complete(id, result: .success(data))
        } else {
            complete(id, result: .failure(UsageError.unavailable("Codex could not read subscription usage. Run codex login in Terminal, then refresh.")))
        }
    }

    private func complete(_ id: Int, result: Result<Data, Error>) {
        deadlines.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)?.resume(with: result)
    }

    func stop(message: String = "Codex disconnected. Try refreshing.", cancelInit: Bool = true) {
        if cancelInit {
            initializingTask?.cancel()
            initializingTask = nil
        }
        if let current = process {
            current.terminationHandler = nil
            if current.isRunning {
                let pid = current.processIdentifier
                current.terminate()
                if pid > 0 {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                        if current.isRunning { kill(pid, SIGKILL) }
                    }
                }
            }
        }
        try? input?.close()
        process = nil
        input = nil
        initialized = false
        for id in Array(pending.keys) {
            complete(id, result: .failure(UsageError.unavailable(message)))
        }
    }
}
