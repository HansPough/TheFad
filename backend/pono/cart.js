/** Pure cart formatting and input validation, shared by route handlers and unit tests. */
export function readPositiveInteger(value, label, { allowZero = false } = {}) {
  const text = String(value ?? '').trim();
  if (!/^(0|[1-9]\d*)$/.test(text)) throw new Error(`${label} must be a whole number.`);
  const number = Number(text);
  if (!Number.isSafeInteger(number) || number < (allowZero ? 0 : 1)) {
    throw new Error(`${label} must be ${allowZero ? 'zero or greater' : 'greater than zero'}.`);
  }
  return number;
}

export function readCartDelta(value) {
  const text = String(value ?? '');
  if (text !== '-1' && text !== '1') throw new Error('Choose a valid quantity change.');
  return Number(text);
}

/** Return only cart rows still backed by a real product and positive integer quantity. */
export function cartLines(products, cart) {
  const byId = new Map((products || []).map((product) => [String(product.product_id), product]));
  const cleanCart = {};
  const lines = [];
  let removed = 0;

  for (const [pid, rawQty] of Object.entries(cart || {})) {
    const productId = Number(pid);
    const qty = Number(rawQty);
    const product = byId.get(pid);
    if (!Number.isSafeInteger(productId) || productId < 1 || !Number.isSafeInteger(qty) || qty < 1 || !product) {
      removed += 1;
      continue;
    }
    cleanCart[String(productId)] = qty;
    lines.push({
      product,
      qty,
      line_total: Number(product.current_price ?? 0) * qty,
      short: qty > Number(product.current_stock ?? 0),
    });
  }
  return { lines, cleanCart, removed };
}
