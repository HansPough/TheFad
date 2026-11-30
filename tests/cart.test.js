import assert from 'node:assert/strict';
import test from 'node:test';

import { cartLines, readCartDelta, readPositiveInteger } from '../backend/pono/cart.js';

test('cart numeric inputs accept only safe whole numbers and +/- one deltas', () => {
  assert.equal(readPositiveInteger('3', 'Quantity'), 3);
  assert.equal(readPositiveInteger('0', 'Quantity', { allowZero: true }), 0);
  assert.equal(readCartDelta('-1'), -1);
  assert.equal(readCartDelta('1'), 1);
  for (const value of ['1.5', '-1', 'Infinity', '', '9007199254740992']) {
    assert.throws(() => readPositiveInteger(value, 'Quantity'));
  }
  for (const value of ['0', '2', '1.0', 'NaN']) assert.throws(() => readCartDelta(value));
});

test('cart lines drop missing products and invalid quantities instead of showing zero-price placeholders', () => {
  const product = { product_id: 4, display_name: 'Basic Tee', current_price: 499, current_stock: 3 };
  const result = cartLines([product], { '4': '2', '8': 1, '4bad': 1, '4duplicate': 'nope' });
  assert.equal(result.lines.length, 1);
  assert.equal(result.lines[0].line_total, 998);
  assert.deepEqual(result.cleanCart, { '4': 2 });
  assert.equal(result.removed, 3);
});
