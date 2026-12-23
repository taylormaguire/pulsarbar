import Foundation
import Testing
import UsageCore
@testable import AIBar

@Test func connectionsRejectImpostorsAndDangerousURLs() {
    for service in [HistoryProvider.claude, .grok, .codex] {
        for address in ["http://accounts.google.com/", "https://accounts.google.com:8443/", "https://user@accounts.google.com/",
                        "https://accounts.google.com.phishing.invalid/", "https://grok.com@phishing.invalid/",
                        "https://claude.ai.phishing.invalid", "https://sso.claude.com.phishing.invalid/",
                        "https://api.workos.com.phishing.invalid/", "https://login.microsoft.com.phishing.invalid/",
                        "http://sso.claude.com/", "https://api.workos.com:8443/",
                        "https://auth.openai.com.phishing.invalid/", "https://example.invalid/",
                        "file:///tmp/login", "data:text/html,fake", "javascript:alert(1)", "about:blank"] {
            #expect(!ProviderSecurity.allowsSignIn(URL(string: address), for: service))
        }
    }
    #expect(ProviderSecurity.allowsSignIn(URL(string: "https://auth.openai.com/oauth/authorize?state=x"), for: .codex))
    #expect(ProviderSecurity.allowsSignIn(URL(string: "https://accounts.google.com/signin"), for: .claude))
    for address in [
        "https://sso.claude.com/sso/start",
        "https://api.workos.com/sso/authorize",
        "https://auth.workos.com/sso/saml/acs/conn_123",
    ] {
        #expect(ProviderSecurity.allowsSignIn(URL(string: address), for: .claude))
        #expect(!ProviderSecurity.allowsSignIn(URL(string: address), for: .grok))
        #expect(!ProviderSecurity.allowsSignIn(URL(string: address), for: .codex))
    }
    for address in [
        "https://login.microsoftonline.com/common/oauth2",
        "https://device.login.microsoftonline.com/common/oauth2/deviceauth",
        "https://certauth.login.microsoftonline.com/common/oauth2",
        "https://login.microsoft.com/common/oauth2",
        "https://login.live.com/oauth20_authorize.srf",
        "https://login.windows.net/tenant/saml2",
        "https://sts.windows.net/tenant/",
        "https://autologon.microsoftazuread-sso.com/tenant/winauth/sso",
        "https://enterpriseregistration.windows.net/enrollmentserver",
        "https://login.microsoftonline.us/common/oauth2",
        "https://login-us.microsoftonline.com/common/oauth2",
        "https://login.partner.microsoftonline.cn/common/oauth2",
        "https://login.chinacloudapi.cn/common/oauth2",
    ] {
        #expect(ProviderSecurity.allowsSignIn(URL(string: address), for: .claude))
        #expect(ProviderSecurity.allowsSignIn(URL(string: address), for: .grok))
    }
    #expect(ProviderSecurity.allowsSignIn(URL(string: "https://accounts.x.ai/"), for: .grok))
    #expect(!ProviderSecurity.allowsSignIn(URL(string: "https://accounts.x.ai/"), for: .claude))
    #expect(!ProviderSecurity.allowsSignIn(URL(string: "https://claude.ai/"), for: .grok))
    #expect(ProviderSecurity.allowsSignIn(URL(string: "https://challenges.cloudflare.com/"), for: .grok, subframe: true))
    #expect(!ProviderSecurity.allowsSignIn(URL(string: "https://challenges.cloudflare.com/"), for: .grok))
    #expect(!GrokUsage.isUsagePage(URL(string: "https://grok.com:1234/dashboard/usage")))
    #expect(!ClaudeUsage.isUsagePage(URL(string: "https://claude.ai:8443/settings/usage")))
    #expect(!ClaudeUsage.isUsagePage(URL(string: "https://user@claude.ai/settings/usage")))
}

@Test func cliOnlyReceivesItsOwnCredentials() {
    let inherited = ["OPENAI_API_KEY": "other", "AMP_API_KEY": "other", "AMP_URL": "https://example.invalid",
                     "NODE_OPTIONS": "--require example", "DYLD_INSERT_LIBRARIES": "library",
                     "PATH": ".", "LANG": "en_US.UTF-8", "HOME": "/tmp/untrusted"]
    let codex = ProviderProcess.environment(inherited: inherited, overrides: ["CODEX_HOME": "/safe", "NODE_OPTIONS": "bad"])
    #expect(codex["CODEX_HOME"] == "/safe")
    #expect(codex["LANG"] == "en_US.UTF-8")
    #expect(codex["HOME"] != "/tmp/untrusted")
    for key in ["AMP_API_KEY", "AMP_URL", "OPENAI_API_KEY", "NODE_OPTIONS", "DYLD_INSERT_LIBRARIES"] { #expect(codex[key] == nil) }
    #expect(ProviderProcess.environment(inherited: inherited, overrides: ["AMP_API_KEY": "selected"])["AMP_API_KEY"] == "selected")
}

@Test func accountPathsAreDerivedAndStorageRejectsLinks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let registry = AccountRegistryFile(url: root.appendingPathComponent("accounts.json"))
    let codex = TrackedAccount(service: .codex, profilePath: "/tmp/untrusted")
    let gemini = TrackedAccount(service: .gemini)
    try registry.save([codex, gemini])
    let accounts = try registry.load()
    #expect(accounts[0].profilePath == root.appendingPathComponent("accounts/\(codex.id.uuidString)").path)
    #expect(accounts[1].profilePath == root.appendingPathComponent("accounts/\(gemini.id.uuidString)").path)
    #expect(throws: UsageError.self) { try AccountRegistryFile.prepareProfile(root) }

    let link = root.appendingPathComponent("link.json")
    try fm.createSymbolicLink(at: link, withDestinationURL: registry.url)
    #expect(throws: UsageError.self) { try HistoryFile(url: link).load() }
    #expect(throws: UsageError.self) { try HistoryFile(url: link).save(UsageHistoryArchive()) }
    #expect(throws: UsageError.self) { try PrivateFile.read(registry.url, limit: 1) }
    #expect(try registry.load() == accounts)
    let duplicatePrimary = TrackedAccount(id: TrackedAccount.primary(.codex).id, service: .gemini, isPrimary: true)
    try registry.save([duplicatePrimary])
    #expect(throws: UsageError.self) { try registry.load() }
}

@Test func cliRejectsWritableBinaryAndSupportsPrivateSymlinks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let executable = root.appendingPathComponent("provider")
    let link = root.appendingPathComponent("provider-link")
    try PrivateFile.write(Data("#!/bin/false".utf8), to: executable, limit: 100, executable: true)
    try fm.createSymbolicLink(at: link, withDestinationURL: executable)
    #expect(ProviderProcess.isTrustedExecutable(link.path))
    try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: executable.path)
    #expect(!ProviderProcess.isTrustedExecutable(link.path))
    #expect(!ProviderProcess.isTrustedExecutable(root.path))
}

@Test func extremeProviderAndHistoryDatesFailBeforeCountdownFormatting() {
    let codex = Data(#"{"rateLimits":{"primary":{"usedPercent":5,"resetsAt":1e100}}}"#.utf8)
    #expect(throws: UsageError.self) { try CodexUsage.decode(codex) }
    #expect(throws: UsageError.self) { try PrivateFile.decode(Date.self, from: Data("1e100".utf8)) }
    #expect(GrokUsage.resetDate("Resets in 9999999999999999999999d", at: Date()) == nil)
}

@Test @MainActor func secondaryReadingsRequireFreshMatchingIdentityForEveryProvider() throws {
    let store = UsageStore(historyURL: nil, startServices: false)
    for service in HistoryProvider.allCases {
        var account = TrackedAccount(service: service, email: "work@example.invalid")
        account.observedEmail = account.email
        store.trackedAccounts.append(account)
        let reading = AccountReading(account: account, snapshot: UsageSnapshot(windows: []))
        let priorCount = store.history.archive.samples.count
        for identity in [nil, "", "other@example.invalid", "invalid"] {
            #expect(!store.acceptReading(reading, email: identity))
            #expect(store.additionalReadings[account.id]?.snapshot == nil)
            #expect(store.additionalReadings[account.id]?.error?.contains("Reconnect") == true)
            #expect(store.history.archive.samples.count == priorCount)
        }
        #expect(store.acceptReading(reading, email: "Work@example.invalid"))
        #expect(store.history.archive.samples.count == priorCount + 1)
        #expect(store.additionalReadings[account.id]?.error == nil)
        #expect(!store.acceptReading(reading, email: nil))
        #expect(store.additionalReadings[account.id]?.snapshot == nil)
    }
    let primary = TrackedAccount.primary(.grok)
    #expect(store.acceptReading(AccountReading(account: primary, snapshot: UsageSnapshot(windows: [])), email: nil))
    #expect(store.additionalReadings[primary.id]?.snapshot != nil)
}

@Test @MainActor func secondaryRenewalsAreCheckedSeparatelyFromUsage() throws {
    let store = UsageStore(historyURL: nil, startServices: false)
    for service in [HistoryProvider.claude, .grok] {
        let account = TrackedAccount(service: service, email: "work@example.invalid")
        store.trackedAccounts.append(account)
        let date = Date().addingTimeInterval(86_400)
        let reading = AccountReading(account: account, snapshot: UsageSnapshot(windows: []))
        #expect(store.acceptReading(reading, email: account.email))
        for identity in [nil, "other@example.invalid"] {
            store.recordSubscriptionRenewal(date, for: account.id, email: identity)
            #expect(store.trackedAccounts.last?.reportedSubscriptionRenewalDate == nil)
            #expect(store.additionalReadings[account.id]?.error?.contains("Renewal unavailable") == true)
        }
        #expect(store.acceptReading(reading, email: account.email))
        store.recordSubscriptionRenewal(date, for: account.id, email: account.email)
        #expect(store.trackedAccounts.last?.reportedSubscriptionRenewalDate == date)
    }
}

@Test @MainActor func failedAccountSaveRollsBackOnlyTheNewTokenAndSurfacesCleanupErrors() {
    for cleanupSucceeds in [true, false] {
        var events: [String] = []
        let reference = Data([1, 2, 3])
        let registration = AccountRegistration(
            save: { _ in events.append("save"); throw UsageError.unavailable("disk error") },
            insertSecret: { _, _ in events.append("insert"); return reference },
            removeSecret: {
                #expect($0 == reference)
                events.append("remove")
                return cleanupSucceeds
            })
        let store = UsageStore(historyURL: nil, startServices: false, registration: registration)
        do {
            _ = try store.addAccount(service: .amp, email: "work@example.invalid", accessToken: "test-token")
            Issue.record("Failed registration published an account")
        } catch {
            #expect(error.localizedDescription.contains("Revoke") == !cleanupSucceeds)
            #expect(!error.localizedDescription.contains("test-token"))
        }
        #expect(events == ["insert", "save", "remove"])
        #expect(store.trackedAccounts == TrackedAccount.defaults)
        #expect(store.additionalReadings.isEmpty)
    }
}

@Test @MainActor func failedCredentialInsertNeverCleansUpOrOverwritesAnExistingItem() {
    let registration = AccountRegistration(
        save: { _ in Issue.record("Account should not have been saved") },
        insertSecret: { _, _ in throw UsageError.unavailable("duplicate") },
        removeSecret: { _ in Issue.record("Must not delete another item's token"); return false })
    let store = UsageStore(historyURL: nil, startServices: false, registration: registration)
    #expect(throws: UsageError.self) { try store.addAccount(service: .amp, email: "work@example.invalid", accessToken: "example") }
    #expect(store.trackedAccounts == TrackedAccount.defaults)
}

@Test @MainActor func successfulAccountRegistrationPublishesOnlyAfterSaving() throws {
    var saved: [TrackedAccount] = []
    let registration = AccountRegistration(
        save: { saved = $0 },
        insertSecret: { _, _ in Issue.record("No token expected"); return Data() },
        removeSecret: { _ in Issue.record("No cleanup expected"); return false })
    let store = UsageStore(historyURL: nil, startServices: false, registration: registration)
    let id = try store.addAccount(service: .gemini, email: "work@example.invalid")
    #expect(store.trackedAccounts == saved)
    #expect(saved.last?.id == id)
    #expect(store.additionalReadings[id]?.account == saved.last)
}

@Test func privateFileRejectsGroupAndWorldWritableDirectoriesAndBillingHashRoutes() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    try PrivateFile.prepareDirectory(root)
    let file = root.appendingPathComponent("secret.json")
    try PrivateFile.write(Data("{}".utf8), to: file, limit: 1024)
    try fm.setAttributes([.posixPermissions: 0o775], ofItemAtPath: root.path)
    #expect(throws: UsageError.self) { try PrivateFile.read(file, limit: 1024) }
    #expect(throws: UsageError.self) { try PrivateFile.write(Data("{}".utf8), to: file, limit: 1024) }
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)

    #expect(!ClaudeUsage.isUsagePage(URL(string: "https://claude.ai/settings/billing#settings/usage")))
    #expect(!ClaudeUsage.isUsagePage(URL(string: "https://claude.ai/settings#settings/usage")))
    #expect(ClaudeUsage.isUsagePage(URL(string: "https://claude.ai/new#settings/usage")))

    let danglingDir = root.appendingPathComponent("dangling-dir")
    try fm.createSymbolicLink(at: danglingDir, withDestinationURL: root.appendingPathComponent("nonexistent"))
    #expect(throws: UsageError.self) { try PrivateFile.read(danglingDir.appendingPathComponent("accounts.json"), limit: 1024) }
}

@Test func grokAndCodexAndAmpParsersRejectUnsafeOrNonFiniteValues() throws {
    let grok = try GrokUsage.parse("Weekly SuperGrok Limit\n22% used\nReset secret private text\n", plan: "SuperGrok secret leaked")
    #expect(grok.windows.first?.resetDescription == nil)
    #expect(grok.plan == nil)

    let badCodex = Data(#"{"rateLimits":{"primary":{"usedPercent":120}}}"#.utf8)
    #expect(throws: UsageError.self) { try CodexUsage.decode(badCodex) }

    let huge = String(repeating: "9", count: 350)
    #expect(throws: UsageError.self) { try AmpUsage.parse("Individual credits: $\(huge) remaining") }
}

@Test @MainActor func codexClientHandlesShortPersistentJsonRpcResponsesWithoutBlocking() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let mockServer = root.appendingPathComponent("mock-codex")
    let futureReset = Int(Date().addingTimeInterval(3_600).timeIntervalSince1970)
    let script = """
    #!/bin/sh
    while IFS= read -r line; do
        case "$line" in
            *'"method":"initialize"'*)
                printf '{"id":1,"result":{"userAgent":"mock-codex/1.0"}}\\n'
                printf '{"method":"remoteControl/status/changed","params":{}}\\n'
                ;;
            *'"method":"account/rateLimits/read"'*)
                printf '{"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":70,"windowDurationMins":10080,"resetsAt":\(futureReset)},"planType":"prolite","credits":{"unlimited":false,"balance":"0E-10"}},"rateLimitResetCredits":{"availableCount":2,"credits":[{"id":"c1","title":"Reset 1","status":"available","expiresAt":\(futureReset)},{"id":"c2","title":"Reset 2","status":"available","expiresAt":\(futureReset)}]}}}\\n'
                ;;
            *'"method":"account/read"'*)
                printf '{"id":3,"result":{"account":{"type":"chatgpt","email":"user@example.invalid","planType":"prolite"}}}\\n'
                ;;
        esac
    done
    """
    try PrivateFile.write(Data(script.utf8), to: mockServer, limit: 8_192, executable: true)

    let client = CodexClient(executablePath: mockServer.path)
    defer { client.stop() }
    let snapshot = try await client.fetch()
    #expect(snapshot.plan == "prolite")
    #expect(snapshot.windows.count == 1)
    #expect(snapshot.windows[0].usedPercent == 70)
    #expect(snapshot.manualResets.count == 2)
    let email = try await client.accountEmail()
    #expect(email == "user@example.invalid")

    let runner = UsageCommandRunner(service: "MockCLI")
    let echoScript = root.appendingPathComponent("mock-echo")
    try PrivateFile.write(Data("#!/bin/sh\nprintf 'ok-short-response'\n".utf8), to: echoScript, limit: 1_024, executable: true)
    let output = try await runner.run(path: echoScript.path, arguments: [], timeoutSeconds: 5)
    #expect(output == "ok-short-response")
}
