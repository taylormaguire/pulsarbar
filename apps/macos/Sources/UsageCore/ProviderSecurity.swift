import Foundation

/// The sign-in browser can visit identity providers, but only the provider's own
/// usage and billing documents may supply readings.
public enum ProviderSecurity {
    public static func secureHost(_ url: URL?) -> String? {
        guard let url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        return url.host?.lowercased()
    }

    public static func allowsSignIn(_ url: URL?, for service: HistoryProvider, subframe: Bool = false) -> Bool {
        if subframe && url?.absoluteString == "about:blank" { return true }
        guard let host = secureHost(url) else { return false }
        switch service {
        case .codex: return ["auth.openai.com", "login.openai.com", "auth0.openai.com"].contains(host)
        case .claude, .grok:
            if [
                "accounts.google.com",
                "appleid.apple.com",
                "account.apple.com",
                "login.microsoftonline.com",
                "device.login.microsoftonline.com",
                "certauth.login.microsoftonline.com",
                "login.microsoft.com",
                "login.live.com",
                "login.windows.net",
                "sts.windows.net",
                "autologon.microsoftazuread-sso.com",
                "enterpriseregistration.windows.net",
                "login.microsoftonline.us",
                "login-us.microsoftonline.com",
                "login.partner.microsoftonline.cn",
                "login.chinacloudapi.cn",
            ].contains(host) { return true }
            if subframe {
                if ["challenges.cloudflare.com", "www.recaptcha.net", "newassets.hcaptcha.com"].contains(host) { return true }
                if host == "www.google.com", let path = url?.path, path.hasPrefix("/recaptcha/") { return true }
            }
            if service == .claude {
                return ["claude.ai", "sso.claude.com", "auth.anthropic.com", "api.workos.com", "auth.workos.com"].contains(host)
            }
            return ["grok.com", "accounts.x.ai", "auth.x.ai", "x.com", "api.x.com"].contains(host)
        case .amp, .gemini: return false
        }
    }
}
