import AppKit
import WebKit
import Testing
import UsageCore
@testable import AIBar

@Test @MainActor func claudeReadsBootstrapEmailAndFallsBackToAccount() async throws {
    let webView = WKWebView()
    webView.loadHTMLString("<html><body></body></html>", baseURL: URL(string: "https://claude.ai/settings/usage"))
    for _ in 0..<100 where webView.isLoading { try await Task.sleep(for: .milliseconds(20)) }
    for fixture in [
        "const fetch = async path => ({ ok: true, json: async () => ({ account: { email_address: 'claude@example.invalid' } }) });",
        "const fetch = async path => ({ ok: path === 'https://claude.ai/api/account', json: async () => ({ email_address: 'claude@example.invalid' }) });"
    ] {
        let email = try await webView.callAsyncJavaScript(fixture + ClaudeIdentityReader.script, arguments: [:], in: nil, contentWorld: .page) as? String
        #expect(email == "claude@example.invalid")
    }
    let unavailable = try await webView.callAsyncJavaScript("const fetch = async () => ({ok: false});" + ClaudeIdentityReader.script, arguments: [:], in: nil, contentWorld: .page)
    #expect(unavailable is NSNull || unavailable == nil)
}

@Test @MainActor func chatGPTUsesATransparentOfficialMark() throws {
    let url = try #require(ProviderAssetBundle.bundle.url(forResource: "codex-icon.png", withExtension: nil))
    let bitmap = try #require(NSBitmapImageRep(data: Data(contentsOf: url)))
    #expect(bitmap.hasAlpha)
    #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
    #expect(bitmap.pixelsWide > 28)
}

@Test @MainActor func claudeIdentityIsReadAfterUsageDocumentBecomesReady() async throws {
    let connection = ClaudeConnection(dataStoreIdentifier: UUID())
    var observedEmail: String?
    var observedUsage: UsageSnapshot?
    connection.onSnapshot = { snapshot, email in
        observedEmail = email
        observedUsage = snapshot
        return true
    }
    let fixture = WKUserScript(source: """
        window.fetch = async () => ({ok: true, json: async () => ({account: {email_address: 'ready@example.invalid'}})});
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    connection.webView.configuration.userContentController.addUserScript(fixture)
    connection.webView.loadHTMLString("""
        <html><body>
        <script>window.fetch = async () => ({ok: true, json: async () => ({account: {email_address: 'spoof@example.invalid'}})});</script>
        <button>Account · Ultra</button>
        <div>Usage limits</div><div>Current session</div><div>12% used</div>
        <div>Weekly limits</div><div>All models</div><div>24% used</div>
        </body></html>
        """, baseURL: URL(string: "https://claude.ai/settings/usage"))
    for _ in 0..<150 {
        if observedEmail != nil && observedUsage != nil { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(observedEmail == "ready@example.invalid")
    #expect(observedUsage?.windows.first?.usedPercent == 12)
    connection.webView.stopLoading()
}

@Test @MainActor func providerPlanBadgesHideMissingValuesAndRespectSavedLabels() {
    var account = TrackedAccount.primary(.gemini)
    #expect(AccountReading(account: account).planName == nil)
    account.planLabel = "  "
    #expect(AccountReading(account: account).planName == nil)
    account.planLabel = "Google AI Ultra"
    #expect(AccountReading(account: account).planName == "Google AI Ultra")
    #expect(AccountReading(account: TrackedAccount.primary(.codex), snapshot: UsageSnapshot(windows: [], plan: "plus")).planName == "Plus")
}

@Test @MainActor func grokRequiresAnUnambiguousAccountMenuEmailForSecondaryAccounts() async throws {
    let webView = WKWebView()
    webView.loadHTMLString("""
        <main>Weekly limit<br>10% used</main>
        <button>work@example.invalid</button>
        <button data-testid="account-menu">personal@example.invalid</button>
        """, baseURL: URL(string: "https://grok.com/dashboard/usage"))
    for _ in 0..<100 where webView.isLoading { try await Task.sleep(for: .milliseconds(20)) }
    let page = try await webView.evaluateJavaScript(GrokConnection.script, in: nil, contentWorld: .defaultClient) as? [String: Any]
    #expect(page?["accountEmail"] as? String == "personal@example.invalid")
    _ = try await webView.evaluateJavaScript("document.querySelector('[data-testid]').innerText += ' other@example.invalid'")
    let ambiguous = try await webView.evaluateJavaScript(GrokConnection.identityScript, in: nil, contentWorld: .defaultClient)
    #expect(ambiguous is NSNull || ambiguous == nil)
}

@Test @MainActor func claudeHashRouteIgnoresChatAndRequiresVisibleUsageSettings() async throws {
    let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 920, height: 760))
    webView.loadHTMLString("""
        <main><p>Your usage</p><p>This week</p><p>99% used</p><p>Resets Saturday 3:00 AM unrelated message</p></main>
        <div role="dialog" hidden><h1>Settings</h1><h2>Your usage</h2><p>This week</p><p>79% used</p></div>
        <div role="dialog"><h1>Message preview</h1><p>Your usage</p><p>This week</p><p>98% used</p></div>
        """, baseURL: URL(string: "https://claude.ai/chat/123#settings/usage"))
    for _ in 0..<100 where webView.isLoading { try await Task.sleep(for: .milliseconds(20)) }
    func read() async throws -> String? {
        let page = try await webView.evaluateJavaScript(ClaudeConnection.usageScript, in: nil, contentWorld: .defaultClient) as? [String: Any]
        return page?["text"] as? String
    }
    #expect(try await read() == nil)
    _ = try await webView.evaluateJavaScript("document.querySelectorAll('[role=dialog]').forEach(el => el.remove())")
    #expect(try await read() == nil)
    _ = try await webView.evaluateJavaScript("""
        document.body.insertAdjacentHTML('beforeend', '<div role="dialog"><h1>Settings</h1><h2>Your usage</h2><p>Ultra</p><p>This week</p><p>40%</p><p>Fable</p><p>74% of Fable limit</p></div>')
        """)
    let text = try await read()
    let result = try ClaudeUsage.parse(#require(text))
    #expect(result.windows.map(\.usedPercent) == [40, 74])
    #expect(text?.contains("unrelated") == false)
}

@Test func claudeSavesOnlyRecognizedExpiryAndResetValues() throws {
    let snapshot = try ClaudeUsage.parse("""
        Your usage
        This week
        Resets Saturday 3:00 AM private sentence
        40%
        Fable
        Resets something private
        74% of Fable limit
        Limit resets
        1 reset available
        Expires October 22, 3:00 AM private sentence
        Cloud session credits
        Expires 12:59 AM PDT, November 5 private sentence
        $250 of $250 left
        """)
    #expect(snapshot.windows.first?.resetDescription == "Resets Saturday 3:00 AM")
    #expect(snapshot.windows.last?.resetDescription == nil)
    #expect(snapshot.resets.expiryLabel == "Expires October 22, 3:00 AM")
    #expect(snapshot.credits.first?.expiry == "Expires 12:59 AM PDT, November 5")
    #expect(!String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self).contains("private"))
}
