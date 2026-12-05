/* Flash messages fade out on their own. Watches for cart refreshes that inject new ones. */
(() => {
  const LIFETIME = 6000;
  const timers = new WeakMap();
  function schedule(flash) {
    if (timers.has(flash)) return;
    timers.set(flash, setTimeout(() => {
      flash.classList.add('is-leaving');
      setTimeout(() => flash.remove(), 300);
    }, LIFETIME));
  }
  const seen = new Set();
  function scan(root) {
    if (!(root instanceof Element) && root !== document) return;
    if (root.classList?.contains('flash')) seen.add(root);
    root.querySelectorAll?.('.flash').forEach((flash) => seen.add(flash));
    seen.forEach((flash) => { if (flash.isConnected) schedule(flash); else seen.delete(flash); });
  }
  scan(document);
  new MutationObserver((records) => {
    for (const record of records) record.addedNodes.forEach(scan);
  }).observe(document.body, { childList: true, subtree: true });
})();
