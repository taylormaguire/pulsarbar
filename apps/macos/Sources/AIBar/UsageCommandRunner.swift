import Darwin
import Foundation
import UsageCore

private func terminateProcess(_ process: Process) {
    guard process.isRunning else { return }
    let pid = process.processIdentifier
    process.terminate()
    if pid > 0 {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
            if process.isRunning {
                kill(pid, SIGKILL)
            }
        }
    }
}

@MainActor
final class UsageCommandRunner {
    private static let outputLimit = 4_000_000
    private let service: String
    init(service: String = "AMP") { self.service = service }

    private struct Pending {
        let process: Process
        let continuation: CheckedContinuation<String, Error>
        var data: Data?
        var readError: Error?
        var status: Int32?
        var timeout: Task<Void, Never>?
    }
    private var pending: [UUID: Pending] = [:]

    deinit {
        for item in pending.values {
            item.timeout?.cancel()
            item.process.terminationHandler = nil
            if item.process.isRunning { item.process.terminate() }
        }
    }

    func run(path: String, arguments: [String], environment overrides: [String: String] = [:], timeoutSeconds: Double = 40) async throws -> String {
        guard ProviderProcess.isTrustedExecutable(path) else {
            throw UsageError.unavailable("Unsafe \(service) executable path.")
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                process.environment = ProviderProcess.environment(overrides: overrides)
                pending[id] = Pending(process: process, continuation: continuation)

                process.terminationHandler = { [weak self] process in
                    let status = process.terminationStatus
                    Task { @MainActor in
                        self?.pending[id]?.status = status
                        self?.completeIfReady(id)
                    }
                }
                pending[id]?.timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(timeoutSeconds)) } catch { return }
                    self?.finish(id, error: UsageError.unavailable("\(self?.service ?? "Usage service") took too long to respond. Try refreshing."))
                }

                do { try process.run() } catch {
                    try? pipe.fileHandleForReading.close()
                    try? pipe.fileHandleForWriting.close()
                    finish(id, error: UsageError.unavailable("Could not start \(service). Check the CLI installation."))
                    return
                }
                try? pipe.fileHandleForWriting.close()

                let reader = pipe.fileHandleForReading
                let serviceName = service
                let limit = Self.outputLimit
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    defer { try? reader.close() }
                    let fd = reader.fileDescriptor
                    var chunkBuffer = [UInt8](repeating: 0, count: 65_536)
                    var collected = Data()
                    var overflowed = false
                    var readFailed = false
                    while true {
                        let count = chunkBuffer.withUnsafeMutableBytes { raw -> ssize_t in
                            guard let base = raw.baseAddress else { return -1 }
                            return Darwin.read(fd, base, raw.count)
                        }
                        if count < 0 {
                            if errno == EINTR { continue }
                            readFailed = true
                            break
                        }
                        if count == 0 { break }
                        if count > limit - collected.count {
                            overflowed = true
                            terminateProcess(process)
                            break
                        }
                        collected.append(contentsOf: chunkBuffer[..<count])
                    }
                    let finalData = collected
                    let tooLarge = overflowed
                    let failed = readFailed
                    Task { @MainActor in
                        if failed {
                            self?.finish(id, error: UsageError.unavailable("\(serviceName) returned unreadable usage data."))
                        } else if tooLarge {
                            self?.finish(id, error: UsageError.unavailable("\(serviceName) returned too much history data. Try a shorter date range."))
                        } else {
                            self?.pending[id]?.data = finalData
                            self?.completeIfReady(id)
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(id, error: CancellationError())
            }
        }
    }

    private func completeIfReady(_ id: UUID) {
        guard let item = pending[id], item.data != nil, let status = item.status else { return }
        finish(id, error: status == 0 ? nil : UsageError.unavailable("\(service) could not read usage. Check its sign-in, then refresh."))
    }

    private func finish(_ id: UUID, error: Error?) {
        guard let item = pending.removeValue(forKey: id) else { return }
        item.timeout?.cancel()
        item.process.terminationHandler = nil
        terminateProcess(item.process)
        if let error {
            item.continuation.resume(throwing: error)
        } else if let data = item.data, let text = String(data: data, encoding: .utf8) {
            item.continuation.resume(returning: text)
        } else {
            item.continuation.resume(throwing: UsageError.unavailable("\(service) returned unreadable usage data."))
        }
    }

    func stop() {
        for id in Array(pending.keys) { finish(id, error: UsageError.unavailable("\(service) disconnected.")) }
    }
}
