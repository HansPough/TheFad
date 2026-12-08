/**
 * DISCOUNT — staff-only read view. Owner: Po.
 * The admin promo manager lives in admin-promos.js.
 */
import * as db from '../../db.js';
import { flash } from '../../flash.js';
import { renderPage } from '../../render.js';
import { loginRequired } from '../shared/auth.js';

export default function register(router) {
  router.get('/promos', 'promos.index', loginRequired, async (req, res) => {
    const q = String(req.query.q || '').trim();
    const needle = q.toLowerCase();
    let rows = [];
    try {
      rows = (await db.callFunction('fn_list_discounts')).filter((row) => row.status === 'Active');
      if (needle) {
        rows = rows.filter((row) => [row.discount_name, row.discount_percentage, row.linked_products]
          .some((value) => String(value ?? '').toLowerCase().includes(needle)));
      }
    } catch (error) {
      flash(req, 'error', error.message);
    }
    return renderPage(req, res, 'promos.html', { rows, q });
  });
}
