import AppKit
import SwiftUI
import WebKit
import UsageCore

@MainActor
final class GrokConnection: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    private let verifyBillingIdentity: Bool
    var onRenewal: ((Date, String?) -> Void)?
    var onSnapshot: ((UsageSnapshot, String?) -> Bool)?
    var onError: ((String) -> Void)?
    private var billingTask: Task<Void, Never>?
    private var window: NSWindow?
    private var urlObservation: NSKeyValueObservation?
    private var task: Task<Void, Never>?
    private let usageURL = URL(string: "https://grok.com/dashboard/usage")!

    init(identifier: UUID, verifyBillingIdentity: Bool = false) {
        self.verifyBillingIdentity = verifyBillingIdentity
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: identifier)
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 800), configuration: config)
        super.init()
        webView.navigationDelegate = self
        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
            let url = webView.url
            Task { @MainActor in
                guard let self else { return }
                guard GrokUsage.isUsagePage(url) else {
                    self.task?.cancel()
                    self.task = nil
                    self.billingTask?.cancel()
                    return
                }
                self.startExtraction()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        billingTask?.cancel()
        billingTask = nil
        urlObservation?.invalidate()
        urlObservation = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        window?.contentView = nil
        window?.close()
        window = nil
    }

    func refresh() {
        billingTask?.cancel()
        task?.cancel()
        webView.load(URLRequest(url: usageURL))
        task = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(35)) } catch { return }
            self?.onError?("Grok did not report usage. Open Connect Grok to sign in or retry.")
        }
    }

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 800), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = "Connect Grok · PULSARBAR"
            window.contentView = NSHostingView(rootView: GrokSignInView(webView: webView, onRefresh: { [weak self] in self?.refresh() }))
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        refresh()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        task?.cancel()
        task = nil
        guard GrokUsage.isUsagePage(webView.url) else {
            onError?("Sign in through Connect Grok, then open Usage.")
            return
        }
        startExtraction()
    }

    private func startExtraction() {
        task?.cancel()
        billingTask?.cancel()
        task = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<20 {
                guard !Task.isCancelled else { return }
                if GrokUsage.isUsagePage(webView.url),
                   let page = try? await webView.evaluateJavaScript(Self.script, in: nil, contentWorld: .defaultClient) as? [String: Any],
                   !Task.isCancelled, GrokUsage.isUsagePage(webView.url), let text = page["text"] as? String,
                   let snapshot = try? GrokUsage.parse(text, plan: page["plan"] as? String) {
                    let email = page["accountEmail"] as? String
                    guard onSnapshot?(snapshot, email) == true else { return }
                    billingTask = Task { [weak self] in
                        guard let self else { return }
                        if let renewal = await BillingRenewalReader.read("grok", in: webView, verifyIdentity: verifyBillingIdentity),
                           !Task.isCancelled { onRenewal?(renewal.date, renewal.email) }
                    }
                    return
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            onError?("Grok usage is unavailable. Check that the English Usage dashboard is visible in Connect Grok.")
        }
    }

    static let identityScript = #"""
    (() => {
        if (location.origin !== 'https://grok.com' || !['/dashboard/usage', '/dashboard/usage/', '/dashboard/billing', '/dashboard/billing/'].includes(location.pathname)) return null;
        const labels = [...document.querySelectorAll('[data-testid="account-menu"],[aria-label*="account" i],[data-testid*="profile" i]')].map(el => [el.innerText, el.getAttribute('aria-label')].join(' '));
        const addresses = new Set((labels.join(' ').match(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/gi) || []).map(x => x.toLowerCase()));
        return addresses.size === 1 ? [...addresses][0].slice(0, 320) : null;
    })()
    """#

    static let script = #"""
    (() => {
        if (location.origin !== 'https://grok.com' || !['/dashboard/usage', '/dashboard/usage/'].includes(location.pathname)) return null;
        const root = document.querySelector('main') || document.body;
        const text = (root?.innerText || '').slice(0, 80000);
        const plan = text.match(/(?:Current plan|Your plan|Subscription plan)\s*\n\s*([^\n]{1,100})/i)?.[1] || null;
        const accountEmail = \#(identityScript);
        return {text, email: accountEmail, plan, accountEmail};
    })()
    """#

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let allowed = response.canShowMIMEType && ProviderSecurity.allowsSignIn(response.response.url, for: .grok, subframe: !response.isForMainFrame)
        decisionHandler(allowed ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard !action.shouldPerformDownload,
              ProviderSecurity.allowsSignIn(action.request.url, for: .grok, subframe: action.targetFrame?.isMainFrame == false) else { decisionHandler(.cancel); return }
        if action.targetFrame == nil { webView.load(action.request); decisionHandler(.cancel) }
        else { decisionHandler(.allow) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleNavigationError(error)
    }

    private func handleNavigationError(_ error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        task?.cancel()
        task = nil
        onError?("Grok could not load. Check your connection and reconnect.")
    }
}

private struct GrokSignInView: View {
    let webView: WKWebView
    let onRefresh: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Sign in to Grok, then open Usage.").font(.callout)
                Spacer()
                Button("Open Usage") { onRefresh() }
            }.padding(14)
            Divider()
            GrokWebView(webView: webView)
        }
    }
}
private struct GrokWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
