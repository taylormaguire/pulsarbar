(() => {
  const path = location.pathname.replace(/\/$/, '');
  if (location.origin !== 'https://grok.com' || !['/dashboard/usage','/dashboard/billing'].includes(path)) return null;
  const labels = [...document.querySelectorAll('[data-testid="account-menu"],[aria-label*="account" i],[data-testid*="profile" i]')]
    .map(el => [el.innerText, el.getAttribute('aria-label')].join(' '));
  const addresses = new Set((labels.join(' ').match(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/gi) || []).map(x => x.toLowerCase()));
  const email = addresses.size === 1 ? [...addresses][0] : null;
  if (path === '/dashboard/billing') return {email};
  const root = document.querySelector('main') || document.body;
  const text = (root?.innerText || '').slice(0, 32000);
  const plan = text.match(/(?:Current plan|Your plan|Subscription plan)\s*\n\s*([^\n]{1,100})/i)?.[1] || null;
  return {text, email: email?.slice(0, 320) || null, plan};
})()
