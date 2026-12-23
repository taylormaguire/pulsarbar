import Foundation

/// Reads only the signed-in account identity, using the existing Claude web session.
enum ClaudeIdentityReader {
    static let script = """
        const direct = ['/settings/usage', '/settings/usage/'].includes(location.pathname);
        const modal = ['#settings/usage', '#/settings/usage', '#settings/usage/', '#/settings/usage/'].includes(location.hash);
        if (!direct && (!modal || location.pathname === '/settings' || location.pathname.startsWith('/settings/'))) return null;
        """ + request

    static let billingScript = """
        if (!['/settings/billing', '/settings/billing/'].includes(location.pathname)) return null;
        """ + request

    private static let request = """
        if (location.origin !== 'https://claude.ai') return null;
        const emailFrom = value => {
          const email = value?.account?.email_address ?? value?.account?.email ??
                        value?.email_address ?? value?.email;
          return typeof email === 'string' && email.length <= 320 && /^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$/.test(email) ? email : null;
        };
        for (const path of ['/api/bootstrap', '/api/account']) {
          try {
            const response = await fetch(new URL(path, location.origin).href, { mode: 'same-origin', credentials: 'same-origin', redirect: 'error', cache: 'no-store' });
            if (!response.ok) continue;
            const email = emailFrom(await response.json());
            if (email) return email;
          } catch (_) {}
        }
        return null;
        """
}
