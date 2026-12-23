import AppKit
import Security
import SwiftUI
import WebKit
import UsageCore

@MainActor
final class ClaudeConnection: NSObject, WKNavigationDelegate, ObservableObject {
    let webView: WKWebView
    fileprivate final class StatusBridge: ObservableObject {
        @Published var status = "Sign in to Claude, then open Usage."
    }
    private let statusBridge = StatusBridge()
    var status: String {
        get { statusBridge.status }
        set {
            statusBridge.status = newValue
            objectWillChange.send()
        }
    }
    var onRenewal: ((Date, String?) -> Void)?
    private let verifyIdentity: Bool
    private var accountPlan: String?
    private let metadataRunner = UsageCommandRunner(service: "Claude")
    var onSnapshot: ((UsageSnapshot, String?) -> Bool)?
    var onError: ((String) -> Void)?
    private var billingTask: Task<Void, Never>?
    private var window: NSWindow?
    private var extractionTask: Task<Void, Never>?
    private var navigationTimeout: Task<Void, Never>?
    private var urlObservation: NSKeyValueObservation?
    private var emittedSnapshotForCurrentLoad = false
    private var redirectedFromHome = false
    private let usageURL = URL(string: "https://claude.ai/settings/usage")!

    init(dataStoreIdentifier: UUID? = nil) {
        verifyIdentity = dataStoreIdentifier != nil
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStoreIdentifier.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .default()
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 960, height: 680), configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
            let url = webView.url
            Task { @MainActor in
                guard let self else { return }
                guard ClaudeUsage.isUsagePage(url) else {
                    let wasExtracting = self.extractionTask != nil
                    self.extractionTask?.cancel()
                    self.extractionTask = nil
                    self.billingTask?.cancel()
                    if wasExtracting && !self.emittedSnapshotForCurrentLoad {
                        self.reportError("Sign in through Connect Claude to view your subscription usage.")
                    }
                    return
                }
                self.startExtraction()
            }
        }
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    }

    func show() {
        prepareWindow()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        refresh()
    }

    func prepareWindow() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 740), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "Connect Claude · PULSARBAR"
            window.contentView = NSHostingView(rootView: ClaudeSignInView(webView: webView, statusBridge: statusBridge, onRefresh: { [weak self] in self?.refresh() }))
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    func stop() {
        extractionTask?.cancel()
        extractionTask = nil
        billingTask?.cancel()
        billingTask = nil
        navigationTimeout?.cancel()
        navigationTimeout = nil
        urlObservation?.invalidate()
        urlObservation = nil
        metadataRunner.stop()
        webView.stopLoading()
        webView.navigationDelegate = nil
        window?.contentView = nil
        window?.close()
        window = nil
    }

    func refresh() {
        billingTask?.cancel()
        accountPlan = nil
        emittedSnapshotForCurrentLoad = false
        redirectedFromHome = false
        // Give the responsive Usage page a real viewport during background refreshes.
        prepareWindow()
        extractionTask?.cancel()
        extractionTask = nil
        navigationTimeout?.cancel()
        status = "Loading Claude usage…"
        webView.load(URLRequest(url: usageURL))
        navigationTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.reportError("Claude took too long to load. Open Connect Claude to sign in or retry.")
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationTimeout?.cancel()
        extractionTask?.cancel()
        if !ClaudeUsage.isUsagePage(webView.url),
           let url = webView.url,
           ProviderSecurity.secureHost(url) == "claude.ai",
           url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "new",
           !redirectedFromHome {
            redirectedFromHome = true
            webView.load(URLRequest(url: usageURL))
            return
        }
        guard ClaudeUsage.isUsagePage(webView.url) else {
            reportError("Sign in through Connect Claude to view your subscription usage.")
            return
        }
        redirectedFromHome = false
        startExtraction()
    }

    private func startExtraction() {
        extractionTask?.cancel()
        billingTask?.cancel()
        accountPlan = nil
        extractionTask = Task { [weak self] in
            guard let self else { return }
            var readings = ClaudeReadingState()
            var identityAttempts = 0
            var currentEmail: String?
            var attemptedBilling = false
            for _ in 0..<20 {
                guard !Task.isCancelled else { return }
                if let snapshot = await self.extract(), !Task.isCancelled {
                    if currentEmail == nil, identityAttempts < 3, ClaudeUsage.isUsagePage(self.webView.url) {
                        identityAttempts += 1
                        if let email = try? await self.webView.callAsyncJavaScript(ClaudeIdentityReader.script, arguments: [:], in: nil, contentWorld: .defaultClient) as? String,
                           !Task.isCancelled, ClaudeUsage.isUsagePage(self.webView.url) {
                            currentEmail = email
                            if self.accountPlan == nil {
                                let home = FileManager.default.homeDirectoryForCurrentUser.path
                                let candidates = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
                                if let path = candidates.first(where: { ProviderProcess.isTrustedExecutable($0) }),
                                   let result = try? await self.metadataRunner.run(path: path, arguments: ["auth", "status", "--json"], timeoutSeconds: 8),
                                   let plan = ClaudeUsage.cliPlan(Data(result.utf8), matching: email) { self.accountPlan = plan }
                            }
                        }
                    }
                    guard !Task.isCancelled, ClaudeUsage.isUsagePage(self.webView.url) else { return }
                    let snapshot = UsageSnapshot(windows: snapshot.windows, plan: snapshot.plan ?? self.accountPlan, fetchedAt: snapshot.fetchedAt,
                                                 resets: snapshot.resets, credits: snapshot.credits, manualResets: snapshot.manualResets)
                    if readings.observe(snapshot) {
                        if self.verifyIdentity, attemptedBilling {
                            currentEmail = try? await self.webView.callAsyncJavaScript(ClaudeIdentityReader.script, arguments: [:], in: nil, contentWorld: .defaultClient) as? String
                        }
                        guard !Task.isCancelled, ClaudeUsage.isUsagePage(self.webView.url) else { return }
                        guard self.onSnapshot?(snapshot, currentEmail) == true else {
                            self.billingTask?.cancel()
                            self.status = "Couldn’t verify this account. Check the email in PULSARBAR and sign in again."
                            return
                        }
                        self.emittedSnapshotForCurrentLoad = true
                        self.status = "Connected. Usage is now available in your menu bar."
                    }
                    if !attemptedBilling {
                        attemptedBilling = true
                        self.billingTask = Task { [weak self] in
                            guard let self else { return }
                            if let renewal = await BillingRenewalReader.read("claude", in: self.webView, verifyIdentity: self.verifyIdentity),
                               !Task.isCancelled { self.onRenewal?(renewal.date, renewal.email) }
                        }
                    }
                    if readings.isComplete { return }
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            if readings.latest == nil {
                self.reportError("Claude usage is unavailable. Open Connect Claude and check that the English Usage page is visible.")
            }
        }
    }

    static let usageScript = """
        (() => {
            if (location.origin !== 'https://claude.ai') return null;
            const direct = ['/settings/usage', '/settings/usage/'].includes(location.pathname);
            const modal = ['#settings/usage', '#/settings/usage', '#settings/usage/', '#/settings/usage/'].includes(location.hash);
            if (!direct && (!modal || location.pathname === '/settings' || location.pathname.startsWith('/settings/'))) return null;
            const visible = el => el.getClientRects().length && !el.closest('[hidden], [aria-hidden="true"], [inert]') &&
                getComputedStyle(el).visibility === 'visible';
            const looksLikeUsage = el => {
                const text = el.innerText.slice(0, 80000);
                return /^(?:your usage|usage limits|weekly limits)(?:[ \\t]+(?:free|pro|max|ultra|team|enterprise)\\b.*)?$/im.test(text)
                    && /^(?:current session|this week|all models|fable(?: this week)?)$/im.test(text);
            };
            const dialogs = [...document.querySelectorAll('[role="dialog"],[aria-modal="true"],dialog[open]')].filter(visible);
            const isSettings = el => {
                const label = el.getAttribute('aria-label') || document.getElementById(el.getAttribute('aria-labelledby'))?.innerText || '';
                return /^settings(?:\\s*[-·:]\\s*usage)?$/i.test(label.trim()) ||
                    /^settings$/im.test(el.innerText) ||
                    [...el.querySelectorAll('[aria-selected="true"], [aria-current="page"]')].some(tab => /^usage$/i.test(tab.innerText.trim()));
            };
            let root = dialogs.find(el => (!modal || isSettings(el)) && looksLikeUsage(el));
            // A hash can be attached to any conversation. Never inspect the
            // underlying main/body in that case, or behind an unrelated modal.
            if (!root && (modal || !direct || dialogs.length)) return null;
            if (!root) {
                const mains = [...document.querySelectorAll('main')].filter(visible);
                root = mains.find(looksLikeUsage);
                if (!root && mains.length === 0 && looksLikeUsage(document.body)) root = document.body;
            }
            if (!root) return null;
            const switches = [...root.querySelectorAll('[role="switch"], input[type="checkbox"]')];
            const creditSwitch = switches.find(el => {
                const labelled = (el.getAttribute('aria-labelledby') || '').split(/\\s+/)
                    .map(id => document.getElementById(id)?.textContent || '').join(' ');
                const label = el.getAttribute('aria-label') || labelled ||
                    [...(el.labels || [])].map(label => label.textContent).join(' ');
                return label.trim().toLowerCase() === 'usage credits';
            });
            const checked = creditSwitch?.getAttribute('aria-checked');
            const enabled = checked === 'true' ? true : checked === 'false' ? false :
                creditSwitch?.tagName === 'INPUT' ? creditSwitch.checked : null;
            const accountLabels = [...document.querySelectorAll('nav button, aside button, [data-testid="account-menu"], button[aria-label*="account" i]'), ...root.querySelectorAll('button')].map(button => button.innerText || button.getAttribute('aria-label') || '')
                .filter(label => label.length <= 180 && /[·\\n]\\s*(?:free|pro|ultra|max(?:\\s*\\((?:5|20)[x×]\\))?|team|enterprise)\\s*$/i.test(label)).slice(0, 100);
            return { text: root.innerText.slice(0, 80000), usageCreditsEnabled: enabled, accountLabels };
        })()
        """

    private func extract() async -> UsageSnapshot? {
        guard ClaudeUsage.isUsagePage(webView.url) else { return nil }
        do {
            let value = try await webView.evaluateJavaScript(Self.usageScript, in: nil, contentWorld: .defaultClient)
            guard !Task.isCancelled, ClaudeUsage.isUsagePage(webView.url), let page = value as? [String: Any], let text = page["text"] as? String else { return nil }
            let snapshot = try ClaudeUsage.parse(text, usageCreditsEnabled: page["usageCreditsEnabled"] as? Bool)
            if let plan = ClaudeUsage.accountPlan(labels: page["accountLabels"] as? [String] ?? []) {
                accountPlan = plan
                return UsageSnapshot(windows: snapshot.windows, plan: plan, fetchedAt: snapshot.fetchedAt, resets: snapshot.resets, credits: snapshot.credits, manualResets: snapshot.manualResets)
            }
            return snapshot
        } catch { return nil }
    }

    private func reportError(_ message: String) {
        status = message
        onError?(message)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error)
    }

    private func handleNavigationError(_ error: Error) {
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else { return }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
        navigationTimeout?.cancel()
        reportError("Claude could not load. Check your connection and reload.")
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let host = space.host.lowercased()
        guard space.authenticationMethod == NSURLAuthenticationMethodClientCertificate,
              space.protocol?.lowercased() == "https",
              space.port == 443,
              challenge.previousFailureCount == 0,
              ["device.login.microsoftonline.com", "certauth.login.microsoftonline.com"].contains(host),
              let issuers = space.distinguishedNames, !issuers.isEmpty else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let query: [CFString: Any] = [
            kSecClass: kSecClassIdentity,
            kSecMatchIssuers: issuers as CFArray,
            kSecReturnRef: true,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let raw = item, CFGetTypeID(raw) == SecIdentityGetTypeID() {
            let identity = raw as! SecIdentity
            var cert: SecCertificate?
            let certs = SecIdentityCopyCertificate(identity, &cert) == errSecSuccess ? cert.map { [$0] } : nil
            completionHandler(.useCredential, URLCredential(identity: identity, certificates: certs, persistence: .forSession))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let allowed = response.canShowMIMEType && ProviderSecurity.allowsSignIn(response.response.url, for: .claude, subframe: !response.isForMainFrame)
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.cancel)
            return
        }
        guard ProviderSecurity.allowsSignIn(navigationAction.request.url, for: .claude, subframe: navigationAction.targetFrame?.isMainFrame == false) else {
            if navigationAction.targetFrame?.isMainFrame != false {
                if let host = ProviderSecurity.secureHost(navigationAction.request.url) {
                    status = "Blocked sign-in redirect to \(host)."
                } else {
                    status = "Blocked unsupported sign-in redirect."
                }
            }
            decisionHandler(.cancel)
            return
        }
        // Keep sign-in links that open a new tab in this connection window.
        if navigationAction.targetFrame == nil {
            webView.load(navigationAction.request)
            decisionHandler(.cancel)
        } else {
            decisionHandler(.allow)
        }
    }
}

private struct ClaudeWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

private struct ClaudeSignInView: View {
    let webView: WKWebView
    @ObservedObject var statusBridge: ClaudeConnection.StatusBridge
    let onRefresh: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Connect your Claude account").font(.headline)
                    Text(statusBridge.status).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open Usage") { onRefresh() }
            }.padding(16)
            Divider()
            ClaudeWebView(webView: webView)
        }
    }
}
