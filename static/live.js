/* Refreshes read-mostly screens so changes from other sessions show up without a manual reload. */
(function () {
  const LIVE_PAGES = new Set([
    '/',
    '/dashboard',
    '/attendance',
    '/attendance/everyone',
    '/attendance/overtime',
    '/admin/products',
    '/inventory',
    '/inventory/history',
  ]);
  if (!LIVE_PAGES.has(location.pathname)) return;

  const INTERVAL_MS = 10000;
  const SCROLL_KEY = 'live-scroll:' + location.pathname + location.search;

  if ('scrollRestoration' in history) history.scrollRestoration = 'manual';
  window.addEventListener('load', function () {
    const saved = sessionStorage.getItem(SCROLL_KEY);
    if (saved !== null) {
      sessionStorage.removeItem(SCROLL_KEY);
      window.scrollTo(0, Number(saved) || 0);
    }
  });

  const initial = new Map();
  document.querySelectorAll('input, textarea, select').forEach(function (el) {
    initial.set(el, el.type === 'checkbox' || el.type === 'radio' ? el.checked : el.value);
  });

  function isEditing() {
    const el = document.activeElement;
    return !!el && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName));
  }

  function hasEdits() {
    for (const [el, value] of initial) {
      if (el.disabled) continue;
      const current = el.type === 'checkbox' || el.type === 'radio' ? el.checked : el.value;
      if (current !== value) return true;
    }
    return false;
  }

  function canRefresh() {
    return !document.hidden
      && !document.querySelector('dialog[open]')
      && !isEditing()
      && !hasEdits();
  }

  let reloading = false;
  setInterval(function () {
    if (reloading || !canRefresh()) return;
    reloading = true;
    try { sessionStorage.setItem(SCROLL_KEY, String(window.scrollY)); } catch { /* storage may be blocked */ }
    location.reload();
  }, INTERVAL_MS);
})();
