import Foundation
import UsageCore

@MainActor
final class GeminiClient {
    private let runner = UsageCommandRunner(service: "Antigravity")
    private var cached: GeminiSnapshot?
    private let profilePath: String?
    init(profilePath: String? = nil) { self.profilePath = profilePath }
    var accountEmail: String? {
        let root = profilePath.map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini")
        guard let data = try? PrivateFile.read(root.appendingPathComponent("google_accounts.json"), limit: 1_048_576),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return value["active"] as? String
    }
    static var executablePath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
            .first { ProviderProcess.isTrustedExecutable($0) }
    }
    func fetch(force: Bool = false) async throws -> GeminiSnapshot {
        if !force, profilePath == nil, let cached, Date().timeIntervalSince(cached.fetchedAt) < 60 { return cached }
        guard let path = Self.executablePath else {
            throw UsageError.unavailable("Install Antigravity CLI (agy) and sign in to read your Google model allowances.")
        }
        if let profilePath { try AccountRegistryFile.prepareProfile(URL(fileURLWithPath: profilePath)) }
        let output = try await runner.run(path: path, arguments: ["usage", "--json"], environment: profilePath.map { ["ANTIGRAVITY_GEMINI_DIR": $0, "AGY_CLI_FORCE_FILE_TOKEN_STORAGE": "1"] } ?? [:])
        let snapshot = try GeminiUsage.decode(Data(output.utf8))
        cached = snapshot
        return snapshot
    }
    func stop() { runner.stop() }
}
