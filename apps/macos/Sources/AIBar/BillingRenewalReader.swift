import AppKit
import WebKit
import UsageCore

/// A separate, hidden page shares the existing account session without navigating the usage view.
@MainActor final class BillingRenewalReader: NSObject, WKNavigationDelegate {
    static let script: String = ProviderAssetBundle.bundle.url(forResource: "billing-renewal", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    private static var lastAttempt: [String: Date] = [:]
    private static let cooldownSeconds: TimeInterval = 900

    private let webView: WKWebView
    private let url: URL
    private let container: NSWindow
    private init(url: URL, dataStore: WKWebsiteDataStore, userAgent: String?) {
        self.url = url
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800), configuration: config)
        container = NSWindow(contentRect: webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        container.isReleasedWhenClosed = false
        container.contentView = webView
        container.contentView?.layoutSubtreeIfNeeded()
        webView.customUserAgent = userAgent
        webView.navigationDelegate = self
    }
    static func read(_ service: String, in source: WKWebView, verifyIdentity: Bool) async -> (date: Date, email: String?)? {
        let routes = ["claude": "https://claude.ai/settings/billing", "grok": "https://grok.com/dashboard/billing"]
        guard let address = routes[service], let url = URL(string: address), !script.isEmpty else { return nil }
        let storeKey = "\(service):\(ObjectIdentifier(source.configuration.websiteDataStore))"
        let now = Date()
        if let previous = lastAttempt[storeKey], now.timeIntervalSince(previous) < cooldownSeconds {
            return nil
        }
        lastAttempt[storeKey] = now
        let reader = BillingRenewalReader(url: url, dataStore: source.configuration.websiteDataStore, userAgent: source.customUserAgent)
        return await reader.read(verifyIdentity: verifyIdentity)
    }
    private func read(verifyIdentity: Bool) async -> (date: Date, email: String?)? {
        webView.load(URLRequest(url: url))
        defer {
            webView.stopLoading()
            webView.navigationDelegate = nil
            container.contentView = nil
            container.close()
        }
        for _ in 0..<20 {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
            guard !Task.isCancelled else { return nil }
            guard matches(webView.url), let host = url.host else { continue }
            let body = """
                if (location.origin !== expectedOrigin || location.pathname.replace(/\\/$/, '') !== expectedPath) return null;
                const extract = (() => { const globalThis = {}; \(Self.script); return globalThis.PulsarBilling.extract; })();
                return extract((document.querySelector('main') || document.body)?.innerText.slice(0, 80000));
                """
            if let value = try? await webView.callAsyncJavaScript(body, arguments: ["expectedOrigin": "https://\(host)", "expectedPath": url.path], in: nil, contentWorld: .defaultClient) as? String,
               !Task.isCancelled, matches(webView.url),
               let date = SubscriptionRenewal.reportedDate(value), date >= Calendar.current.startOfDay(for: Date()) {
                guard verifyIdentity else { return (date, nil) }
                let script = host == "claude.ai" ? ClaudeIdentityReader.billingScript : "return " + GrokConnection.identityScript
                let email = try? await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient) as? String
                guard !Task.isCancelled, matches(webView.url) else { return nil }
                return (date, email)
            }
        }
        return nil
    }
    private func normalizedPath(_ url: URL?) -> String? {
        guard let path = url?.path else { return nil }
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
    private func matches(_ target: URL?) -> Bool {
        ProviderSecurity.secureHost(target) == url.host && normalizedPath(target) == normalizedPath(url)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType && matches(response.response.url) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(!action.shouldPerformDownload && matches(action.request.url) ? .allow : .cancel)
    }
}
