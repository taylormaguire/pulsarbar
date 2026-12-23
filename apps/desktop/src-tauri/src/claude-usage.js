(() => {
  if (location.origin !== 'https://claude.ai') return null;
  const billing = ['/settings/billing','/settings/billing/'].includes(location.pathname);
  const direct = ['/settings/usage','/settings/usage/'].includes(location.pathname);
  const modal = ['#settings/usage','#/settings/usage','#settings/usage/','#/settings/usage/'].includes(location.hash);
  if (!billing && !direct && (!modal || location.pathname === '/settings' || location.pathname.startsWith('/settings/'))) return null;
  // A hash can appear on any chat URL. Only accept a visible Settings dialog.
  const visible = el => el.getClientRects().length && !el.closest('[hidden],[aria-hidden="true"],[inert]') && getComputedStyle(el).visibility === 'visible';
  const heading = /^(?:Your usage|Usage limits|Weekly limits)(?:[ \t]+(?:Free|Pro|Max|Ultra|Team|Enterprise)\b.*)?$/im;
  const looksLikeUsage = el => heading.test(el.innerText) && /^(?:Current session|This week|All models|Fable(?: this week)?)$/im.test(el.innerText);
  const settingsDialog = el => {
    const label = el.getAttribute('aria-label') || document.getElementById(el.getAttribute('aria-labelledby'))?.innerText || '';
    return /^settings(?:\s*[-·:]\s*usage)?$/i.test(label.trim()) || /^settings$/im.test(el.innerText)
      || [...el.querySelectorAll('[aria-selected="true"],[aria-current="page"]')].some(tab => /^usage$/i.test(tab.innerText.trim()));
  };
  let root;
  if (!billing) {
    const dialogs = [...document.querySelectorAll('[role="dialog"],[aria-modal="true"],dialog[open]')].filter(visible);
    root = dialogs.find(el => (!modal || settingsDialog(el)) && looksLikeUsage(el));
    if (!root && (modal || dialogs.length || !direct)) return null;
    if (!root) root = [...document.querySelectorAll('main')].find(el => visible(el) && looksLikeUsage(el));
    if (!root) return null;
  }
  // WebView2 serializes a Promise as an empty object. Start one same-origin
  // lookup per document, clear on transient failure so later polls retry, and
  // pick up its result on the next synchronous poll.
  const identity = Symbol.for('pulsarbar.claude.identity');
  if (!Object.hasOwn(window, identity)) {
    const entry = { pending: true, email: null };
    Object.defineProperty(window, identity, { value: entry, enumerable: false, configurable: true, writable: false });
    void (async () => {
      let found = null;
      for (const url of ['/api/bootstrap','/api/account']) {
        try {
          const response = await fetch(url, { credentials:'same-origin', mode:'same-origin', redirect:'error', cache:'no-store' });
          if (!response.ok) continue;
          const d = await response.json();
          const email = d?.account?.email_address ?? d?.account?.email ?? d?.email_address ?? d?.email;
          if (typeof email === 'string' && email.length <= 320 && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
            found = email;
            break;
          }
        } catch {}
      }
      if (found) {
        entry.email = found;
        entry.pending = false;
        Object.freeze(entry);
      } else if (window[identity] === entry) {
        delete window[identity];
      }
    })();
  }
  const email = typeof window[identity]?.email === 'string' ? window[identity].email.slice(0, 320) : null;
  if (billing) return {email};
  const text = root.innerText;
  const start = text.search(heading);
  const sw = [...root.querySelectorAll('[role="switch"],input[type="checkbox"]')]
    .find(el => (el.getAttribute('aria-label') || '').trim().toLowerCase() === 'usage credits');
  const checked = sw?.getAttribute('aria-checked');
  const accountLabels = [...document.querySelectorAll('nav button, aside button, [data-testid="account-menu"], button[aria-label*="account" i]'), ...root.querySelectorAll('button')].map(b => b.innerText || b.getAttribute('aria-label') || '')
    .filter(s => s.length <= 150 && /[·\n]\s*(?:Free|Pro|Ultra|Max|Team|Enterprise)\b/i.test(s)).slice(0, 5);
  return {
    text: text.slice(start, start + 32000),
    email,
    accountLabels,
    usageCreditsEnabled: checked === 'true' ? true : checked === 'false' ? false : sw?.tagName === 'INPUT' ? sw.checked : null
  };
})()
