import assert from 'node:assert/strict';
import test from 'node:test';

import { changesFor, detailSentence } from '../backend/po/audit.js';

test('audit update shows only changed fields using readable labels and roles', () => {
  const changes = changesFor(
    { first_name: 'Admin', last_name: 'User', user_type: 'AD', password_hash: 'hidden', user_id: 10 },
    { first_name: 'Manager', last_name: 'User', user_type: 'AD', password_hash: 'changed', user_id: 10 },
    'UPDATE',
  );
  assert.deepEqual(changes, [{ field: 'First name', before: 'Admin', after: 'Manager' }]);
  assert.equal(detailSentence('UPDATE', 'users', changes), 'Updated staff account · First name: Admin → Manager');
});

test('audit create and delete show human-readable values without secret or ID fields', () => {
  const created = changesFor({ password_hash: 'hidden' }, {
    username: 'manager', user_type: 'AD', is_active: true, user_id: 12, approval_pin: 'hidden',
  }, 'INSERT');
  assert.deepEqual(created, [
    { field: 'Username', before: '—', after: 'manager' },
    { field: 'Role', before: '—', after: 'Manager' },
    { field: 'Status', before: '—', after: 'Active' },
  ]);

  const deleted = changesFor({ product_name: 'Basic Tee', current_stock: 5, product_id: 8 }, null, 'DELETE');
  assert.deepEqual(deleted, [
    { field: 'Product', before: 'Basic Tee', after: '—' },
    { field: 'Current stock', before: '5', after: '—' },
  ]);
});
