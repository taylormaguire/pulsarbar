import Foundation
import UsageCore

/// Runs only the CLI's read-only `usage` subcommand using its existing sign-in.
@MainActor
final class AmpClient {
    private let runner = UsageCommandRunner()
    private var cached: AmpSnapshot?
    private let accountID: UUID?
    init(accountID: UUID? = nil) { self.accountID = accountID }
    static var executablePath: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/amp", "\(home)/.amp/bin/amp", "/opt/homebrew/bin/amp", "/usr/local/bin/amp"]
            .first { ProviderProcess.isTrustedExecutable($0) }
    }
    func fetch(force: Bool = false) async throws -> AmpSnapshot {
        if !force, accountID == nil, let cached, Date().timeIntervalSince(cached.fetchedAt) < 300 { return cached }
        let result = try AmpUsage.parse(await command(["usage", "--no-color"], environment: credentials()))
        cached = result
        return result
    }
    func fetchWeek(start: Date, end: Date, account: TrackedAccount) async throws -> AmpWeekReport {
        let environment = try credentials()
        if !account.isPrimary {
            // Detail reports lack an email. Verify the exact credentials used for this request.
            let current = try AmpUsage.parse(await command(["usage", "--no-color"], environment: environment))
            _ = try AccountIdentity.checked(current.email, for: account)
        }
        let formatter = ISO8601DateFormatter()
        let output = try await command(["usage", "--details", "--no-color", "--start", formatter.string(from: start), "--end", formatter.string(from: end)], environment: environment)
        return try AmpUsage.parseWeek(output, start: start, end: end)
    }
    private func credentials() throws -> [String: String] {
        var environment: [String: String] = [:]
        if let accountID {
            guard let token = AccountSecrets.get(accountID) else {
                throw UsageError.unavailable("Connect this AMP account in Settings first.")
            }
            environment["AMP_API_KEY"] = token
        }
        return environment
    }
    private func command(_ arguments: [String], environment: [String: String]) async throws -> String {
        guard let path = Self.executablePath else {
            throw UsageError.unavailable("Install the AMP CLI and run amp login to connect your usage.")
        }
        return try await runner.run(path: path, arguments: arguments, environment: environment)
    }
    func stop() { runner.stop() }
}

