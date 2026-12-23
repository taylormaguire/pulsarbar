import AppKit
import Security
import SwiftUI
import UsageCore

struct AccountReading {
    let account: TrackedAccount
    var snapshot: UsageSnapshot?
    var amp: AmpSnapshot?
    var gemini: GeminiSnapshot?
    var error: String?
    var loading = false
    var planName: String? {
        let value = account.planLabel ?? snapshot?.plan
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (value.prefix(1).uppercased() + value.dropFirst()).replacingOccurrences(of: "x)", with: "×)")
    }
}

struct AccountRegistryFile {
    private static let maxSize = 1_048_576
    let url: URL

    init(url: URL = HistoryFile.defaultURL.deletingLastPathComponent().appendingPathComponent("accounts.json")) {
        self.url = url
    }

    func profilePath(for account: TrackedAccount) -> String? {
        guard !account.isPrimary, account.service == .codex || account.service == .gemini else { return nil }
        return url.deletingLastPathComponent().appendingPathComponent("accounts/\(account.id.uuidString)").path
    }

    static func prepareProfile(_ url: URL) throws {
        let profiles = url.deletingLastPathComponent()
        let container = HistoryFile.defaultURL.deletingLastPathComponent()
        guard UUID(uuidString: url.lastPathComponent) != nil, profiles.path == container.appendingPathComponent("accounts").path else {
            throw UsageError.unavailable("Invalid profile directory.")
        }
        try PrivateFile.prepareDirectory(container)
        try PrivateFile.prepareDirectory(profiles)
        try PrivateFile.prepareDirectory(url)
    }

    func load() throws -> [TrackedAccount] {
        guard let data = try PrivateFile.read(url, limit: Self.maxSize) else { return TrackedAccount.defaults }
        var accounts = try PrivateFile.decode([TrackedAccount].self, from: data)
        let primaryIDs = Set(TrackedAccount.defaults.map(\.id))
        guard Set(accounts.map(\.id)).count == accounts.count, accounts.allSatisfy({ account in
            account.isPrimary ? account.id == TrackedAccount.primary(account.service).id : !primaryIDs.contains(account.id)
        }) else { throw UsageError.unavailable("Account IDs are invalid or duplicated.") }
        for index in accounts.indices {
            // A saved file cannot redirect the CLI to an arbitrary path or another account.
            accounts[index].profilePath = profilePath(for: accounts[index])
        }
        return accounts + (accounts.contains { $0.service == .grok } ? [] : [TrackedAccount.primary(.grok)])
    }
    func save(_ accounts: [TrackedAccount]) throws {
        if url == AccountRegistryFile().url { try PrivateFile.prepareDirectory(url.deletingLastPathComponent()) }
        try PrivateFile.write(JSONEncoder().encode(accounts), to: url, limit: Self.maxSize)
    }
}

enum AccountIdentity {
    static func checked(_ reported: String?, for account: TrackedAccount) throws -> String {
        guard let expected = account.email, !expected.isEmpty else {
            throw UsageError.unavailable("This account has no email to verify. Add it again in Settings.")
        }
        guard let email = reported?.trimmingCharacters(in: .whitespacesAndNewlines),
              email.utf8.count <= 320, email.rangeOfCharacter(from: .controlCharacters) == nil,
              email.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil else {
            throw UsageError.unavailable("\(account.service.name) didn’t confirm the account email. Reconnect as \(expected) and refresh.")
        }
        guard email.caseInsensitiveCompare(expected) == .orderedSame else {
            throw UsageError.unavailable("A different \(account.service.name) account is signed in. Reconnect as \(expected) and refresh.")
        }
        return email
    }
}

/// Add credentials before publishing an account. Rollback is scoped to the newly
/// created Keychain item, even if another item later appears under the same UUID.
struct AccountRegistration {
    var save: ([TrackedAccount]) throws -> Void
    var insertSecret: (String, UUID) throws -> Data = AccountSecrets.insert
    var removeSecret: (Data) -> Bool = AccountSecrets.remove

    func register(_ account: TrackedAccount, alongside accounts: [TrackedAccount], accessToken: String) throws {
        var reference: Data?
        if account.service == .amp {
            let token = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, token.utf8.count <= 8192, token.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw UsageError.unavailable("Enter a valid AMP access token.")
            }
            reference = try insertSecret(token, account.id)
        }
        do { try save(accounts + [account]) }
        catch {
            if let reference, !removeSecret(reference) {
                throw UsageError.unavailable("Couldn’t save this account or remove its AMP token. Revoke the token in AMP settings and remove Keychain item \(account.id.uuidString).")
            }
            throw UsageError.unavailable("Couldn’t save this account. Check your disk space and file permissions, then try again.")
        }
    }
}

enum AccountSecrets {
    private static let service = "com.taylor.aibar.accounts"
    static func insert(_ token: String, for id: UUID) throws -> Data {
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: id.uuidString, kSecValueData as String: Data(token.utf8),
                                   kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                   kSecReturnPersistentRef as String: true]
        var result: CFTypeRef?
        guard SecItemAdd(item as CFDictionary, &result) == errSecSuccess else {
            throw UsageError.unavailable("Couldn’t add the AMP token to Keychain. No existing token was replaced.")
        }
        guard let reference = result as? Data else {
            throw UsageError.unavailable("Keychain didn’t return a reference for the new token. Revoke it in AMP settings and remove Keychain item \(id.uuidString).")
        }
        return reference
    }
    static func remove(_ reference: Data) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecMatchItemList as String: [reference]]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
    static func get(_ id: UUID) -> String? {
        let key: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: id.uuidString, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        guard SecItemCopyMatching(key as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let raw = String(data: data, encoding: .utf8) else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.utf8.count <= 8192,
              token.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return token
    }
}

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?
    func show(store: UsageStore) {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 680), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "AI Usage · Settings"
            window.contentView = NSHostingView(rootView: UsageSettingsView(store: store))
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
