import * as db from '../../db.js';
import { flash } from '../../flash.js';
import { renderPage } from '../../render.js';
import { loginRequired } from '../shared/auth.js';
import { toInt } from '../../utils.js';
import { addDays, isoDate, shopNow } from '../../time.js';

const ORDER_STATUSES = ['Pending', 'Out_for_Delivery', 'Completed', 'Cancelled'];
const FULFILLMENT_TYPES = ['Walk-in', 'Delivery'];
const NON_SALE_STATUSES = new Set(['Cancelled', 'Refunded']);
const DATE_TEXT = /^\d{4}-\d{2}-\d{2}$/;

function defaultRange() {
  const end = shopNow();
  return { start: isoDate(addDays(end, -30)), end: isoDate(end) };
}

function readDate(value, label) {
  const text = String(value ?? '').trim();
  const date = DATE_TEXT.test(text) ? new Date(`${text}T00:00:00+08:00`) : null;
  if (!date || isoDate(date) !== text) throw new Error(`${label} must be a valid date.`);
  return text;
}

function readRange(req) {
  const fallback = defaultRange();
  try {
    const start = req.query.start ? readDate(req.query.start, 'Start date') : fallback.start;
    const end = req.query.end ? readDate(req.query.end, 'End date') : fallback.end;
    if (end < start) throw new Error('The end date must be on or after the start date.');
    return { start, end };
  } catch (error) {
    flash(req, 'error', error.message);
    return fallback;
  }
}

export default function register(router) {
  router.get('/orders', 'orders.index', loginRequired, async (req, res) => {
    const { start, end } = readRange(req);
    const status = ORDER_STATUSES.includes(req.query.status) ? req.query.status : null;
    const fulfillment = FULFILLMENT_TYPES.includes(req.query.fulfillment) ? req.query.fulfillment : '';
    const q = String(req.query.q || '').trim();
    const needle = q.toLowerCase();
    
    let rows = [];
    try {
      rows = await db.callFunction('fn_list_sales', start, end, status);
      if (fulfillment) rows = rows.filter((order) => order.fulfillment_type === fulfillment);
      if (needle) {
        rows = rows.filter((order) => [
          order.sale_id, `#${order.sale_id}`, order.customer_name, order.cashier,
        ].some((value) => String(value ?? '').toLowerCase().includes(needle)));
      }
    } catch (error) {
      flash(req, 'error', error.message);
    }
    
    const total = rows
      .filter((o) => !NON_SALE_STATUSES.has(o.order_status))
      .reduce((sum, o) => sum + Number(o.total_amount ?? 0), 0);
      
    return renderPage(req, res, 'orders.html', {
      rows, start, end, status, fulfillment, q, total,
      statuses: ORDER_STATUSES, fulfillments: FULFILLMENT_TYPES,
    });
  });

  router.get('/orders/:sale_id(\\d+)', 'orders.detail', loginRequired, async (req, res) => {
    const saleId = toInt(req.params.sale_id, null);
    if (!saleId) {
      flash(req, 'error', 'Invalid order id.');
      return res.redirect('/orders');
    }
    let sale = null;
    let items = [];
    try {
      sale = await db.callFunctionOne('fn_get_sale', saleId);
      if (sale) items = await db.callFunction('fn_sale_items', saleId);
    } catch (error) {
      flash(req, 'error', error.message);
    }
    if (!sale) {
      flash(req, 'error', `Order #${saleId} not found.`);
      return res.redirect('/orders');
    }
    return renderPage(req, res, 'order_detail.html', {
      sale,
      items,
      statuses: ORDER_STATUSES,
    });
  });

    router.post('/orders/:sale_id(\\d+)/status', 'orders.set_status', loginRequired, async (req, res) => {
    const saleId = toInt(req.params.sale_id, null);
    const newStatus = String(req.body.new_status || req.body.status || '').trim(); 
    
    if (!saleId || !ORDER_STATUSES.includes(newStatus)) {
      flash(req, 'error', 'Pick a valid order status.');
      return res.redirect(saleId ? `/orders/${saleId}` : '/orders');
    }
    
    // Combine driver name and rider service for the DB
    const driverName = String(req.body.driver_name || '').trim();
    const riderServiceRaw = String(req.body.rider_service || '').trim();
    let riderService = riderServiceRaw;
    if (driverName && riderServiceRaw) {
        riderService = `${driverName} - ${riderServiceRaw}`;
    } else if (driverName) {
        riderService = driverName;
    }
    riderService = riderService || null;
    
    const riderContact = String(req.body.rider_contact || '').trim() || null;

    try {
      await db.callProcedure(
        'sp_update_order_status',
        req.session.user_id,
        saleId,
        newStatus,
        riderService,
        riderContact
      );
      flash(req, 'success', 'Order status updated.');
    } catch (error) {
      flash(req, 'error', error.message);
    }
    return res.redirect(`/orders/${saleId}`);
  });


}