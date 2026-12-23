import AppKit
import Carbon.HIToolbox
import Foundation
import Security
import UsageCore
import UserNotifications

/// Registers system-wide macOS shortcuts via Carbon `RegisterEventHotKey` (requires no Accessibility permission).
@MainActor
final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()
    private static let signature: OSType = 0x504C5352 // "PLSR"
    private static let dashboardID: UInt32 = 1
    private static let hudID: UInt32 = 2

    private var handlerRef: EventHandlerRef?
    private var dashboardRef: EventHotKeyRef?
    private var hudRef: EventHotKeyRef?
    var onToggleDashboard: (() -> Void)?
    var onToggleHUD: (() -> Void)?

    func setEnabled(_ enabled: Bool) {
        unregister()
        guard enabled else { return }
        // Only register inside an actual GUI app process (skip under headless `swift test`).
        guard Bundle.main.bundleIdentifier != nil else { return }

        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == GlobalHotkeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if id == GlobalHotkeyManager.dashboardID {
                            manager.onToggleDashboard?()
                        } else if id == GlobalHotkeyManager.hudID {
                            manager.onToggleHUD?()
                        }
                    }
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &handlerRef
        )
        guard status == noErr else { return }

        let modifiers = UInt32(cmdKey | optionKey)
        let dashKeyID = EventHotKeyID(signature: Self.signature, id: Self.dashboardID)
        _ = RegisterEventHotKey(UInt32(kVK_ANSI_P), modifiers, dashKeyID, GetApplicationEventTarget(), 0, &dashboardRef)

        let hudKeyID = EventHotKeyID(signature: Self.signature, id: Self.hudID)
        _ = RegisterEventHotKey(UInt32(kVK_ANSI_W), modifiers, hudKeyID, GetApplicationEventTarget(), 0, &hudRef)
    }

    func unregister() {
        if let dashboardRef {
            UnregisterEventHotKey(dashboardRef)
            self.dashboardRef = nil
        }
        if let hudRef {
            UnregisterEventHotKey(hudRef)
            self.hudRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }
}

/// Delivers local macOS notifications safely, skipping automatically when running outside an `.app` bundle (e.g., `swift test`).
@MainActor
enum UsageNotificationBridge {
    private static var isAppBundle: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    static func requestPermission(completion: @escaping @MainActor (Bool) -> Void) {
        guard isAppBundle else {
            completion(false)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { completion(granted) }
            }
        }
    }

    static func post(_ alerts: [UsageAlert]) {
        guard isAppBundle, !alerts.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            let request = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
            center.add(request) { _ in }
        }
    }
}

enum OpenRouterKeychain {
    private static let service = "com.taylor.aibar.openrouter"
    private static let account = "default"

    static func save(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw UsageError.unavailable("Enter a valid OpenRouter API key.")
        }
        _ = delete()
        var secretData = Data(trimmed.utf8)
        defer {
            secretData.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress, buf.count > 0 {
                    _ = memset_s(base, buf.count, 0, buf.count)
                }
            }
        }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: secretData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw UsageError.unavailable("Could not save OpenRouter key to Keychain.")
        }
    }

    @discardableResult
    static func delete() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    static func load() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              var data = result as? Data else { return nil }
        defer {
            data.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress, buf.count > 0 {
                    _ = memset_s(base, buf.count, 0, buf.count)
                }
            }
        }
        guard let raw = String(data: data, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 4096,
              trimmed.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return trimmed
    }

    /// Checks Keychain item presence without pulling the secret bytes into heap memory.
    static var isConfigured: Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: kCFBooleanFalse as Any,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }
}

private final class OpenRouterNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum OpenRouterClient {
    private static let maxResponseBytes = 256 * 1024

    static func fetch(apiKey: String) async throws -> OpenRouterCreditSnapshot {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        let delegate = OpenRouterNoRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: OpenRouterCredits.endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("PULSARBAR-macOS", forHTTPHeaderField: "User-Agent")

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UsageError.unavailable("OpenRouter returned an invalid response.")
        }
        guard http.statusCode == 200 else {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw UsageError.unavailable("OpenRouter rejected the saved API key.")
            }
            throw UsageError.unavailable("OpenRouter returned HTTP \(http.statusCode).")
        }
        var data = Data()
        data.reserveCapacity(4096)
        for try await byte in bytes {
            if data.count >= Self.maxResponseBytes {
                throw UsageError.unavailable("OpenRouter response exceeded 256 KB safety limit.")
            }
            data.append(byte)
        }
        return try OpenRouterCredits.decode(data)
    }
}
