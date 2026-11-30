import * as db from '../../db.js';
import { flash } from '../../flash.js';
import { renderPage } from '../../render.js';
import { loginRequired } from '../shared/auth.js';
import { toInt } from '../../utils.js';
import { cartLines, readCartDelta, readPositiveInteger } from './cart.js';

function getCart(req) {
  if (!req.session.cart) req.session.cart = {};
  return req.session.cart;
}

async function loadProducts(q, categoryId) {
  return db.callFunction('fn_list_products', q || null, categoryId, false);
}

function sortByStock(products) {
  return products.slice().sort((a, b) => {
    const oa = Number(a.current_stock ?? 0) <= 0 ? 1 : 0;
    const ob = Number(b.current_stock ?? 0) <= 0 ? 1 : 0;
    return oa - ob;
  });
}

export default function register(router) {
    router.get('/pos', 'pos.index', loginRequired, async (req, res) => {
    const q = String(req.query.q || '').trim();
    let categoryId = null;
    if (req.query.category) {
      try {
        categoryId = toInt(req.query.category, 'Category');
        if (categoryId < 1) throw new Error('Choose a valid category.');
      } catch (error) {
        categoryId = null;
        flash(req, 'error', error.message);
      }
    }
    
    let products = [];
    let categories = [];
    let productsLoaded = false;
    try {
      products = await loadProducts(q, categoryId);
      categories = await db.callFunction('fn_list_categories');
      productsLoaded = true;
    } catch (error) {
      flash(req, 'error', error.message);
    }
    
    const cart = getCart(req);
    const formatted = productsLoaded ? cartLines(products, cart) : { lines: [], cleanCart: cart, removed: 0 };
    if (formatted.removed) {
      req.session.cart = formatted.cleanCart;
      flash(req, 'info', 'Unavailable or invalid cart items were removed. Please check your cart.');
    }
    const lines = formatted.lines;
    const total = lines.reduce((s, l) => s + l.line_total, 0);

    return renderPage(req, res, 'pos.html', {
      products: sortByStock(products),
      lines: lines,
      total: total,
      q,
      category: categoryId,
      categories: categories // <-- Pass the real categories here
    });
  });

  router.post('/pos/cart/add', 'pos.add', loginRequired, async (req, res) => {
    let productId;
    let qty;
    try {
      productId = readPositiveInteger(req.body.product_id, 'Product');
      qty = readPositiveInteger(req.body.quantity || '1', 'Quantity');
    } catch (error) {
      flash(req, 'error', error.message);
      return res.redirect('/pos');
    }
    
    if (!productId || qty < 1) {
      flash(req, 'error', 'Enter a valid product and quantity.');
      return res.redirect('/pos');
    }
    
    let products = [];
    try {
      products = await loadProducts(null, null);
    } catch (error) {
      flash(req, 'error', error.message);
      return res.redirect('/pos');
    }
    
    const product = products.find((p) => Number(p.product_id) === productId);
    if (!product) {
      flash(req, 'error', `Product #${productId} not found.`);
      return res.redirect('/pos');
    }
    
    // fixed: database column is current_stock
    const stock = Number(product.current_stock ?? 0);
    if (!Number.isFinite(stock) || stock <= 0) {
      flash(req, 'error', `${product.display_name || product.product_name} is out of stock.`);
      return res.redirect('/pos');
    }
    
    const cart = getCart(req);
    const key = String(productId);
    const currentQty = Number.isSafeInteger(Number(cart[key])) && Number(cart[key]) > 0 ? Number(cart[key]) : 0;
    const wanted = currentQty + qty;
    cart[key] = Math.min(wanted, stock);
    
    if (cart[key] < wanted) {
      flash(req, 'info', `Only ${stock} in stock. Cart capped at ${stock}.`);
    } else {
      flash(req, 'success', 'Added to cart.');
    }
    return res.redirect('/pos');
  });

      // DB: fn_list_products — keep the cart quantity within stock
  router.post('/pos/cart/update', 'pos.update', loginRequired, async (req, res) => {
    let productId;
    try {
      productId = readPositiveInteger(req.body.product_id, 'Product');
    } catch (error) {
      flash(req, 'error', 'Invalid product.');
      return res.redirect('/pos');
    }

    const cart = getCart(req);
    const key = String(productId);
    let newQty;
    try {
      if (req.body.delta !== undefined) {
        const currentQty = Number.isSafeInteger(Number(cart[key])) && Number(cart[key]) > 0 ? Number(cart[key]) : 0;
        newQty = currentQty + readCartDelta(req.body.delta);
      } else if (req.body.quantity !== undefined) {
        newQty = readPositiveInteger(req.body.quantity, 'Quantity', { allowZero: true });
      } else {
        throw new Error('Choose a quantity change and try again.');
      }
    } catch (error) {
      flash(req, 'error', error.message);
      return res.redirect('/pos');
    }

    if (newQty <= 0) {
      delete cart[key];
      flash(req, 'success', 'Item removed from cart.');
      return res.redirect('/pos');
    }

    let products = [];
    try {
      products = await loadProducts(null, null);
    } catch (error) {
      flash(req, 'error', error.message);
      return res.redirect('/pos');
    }

    const product = products.find((p) => Number(p.product_id) === productId);
    if (!product) {
      delete cart[key];
      flash(req, 'error', 'That product is no longer available and was removed from your cart.');
      return res.redirect('/pos');
    }

    const stock = Number(product.current_stock || 0);
    if (!Number.isFinite(stock) || stock <= 0) {
      delete cart[key];
      flash(req, 'error', `${product.display_name || product.product_name} is out of stock and was removed from your cart.`);
      return res.redirect('/pos');
    }
    cart[key] = Math.min(newQty, stock);

    if (cart[key] < newQty) {
      flash(req, 'info', `Only ${stock} in stock. Cart capped at ${stock}.`);
    }
    return res.redirect('/pos');
  });

  router.post('/pos/cart/clear', 'pos.clear', loginRequired, (req, res) => {
    req.session.cart = {};
    flash(req, 'success', 'Cart cleared.');
    return res.redirect('/pos');
  });

  router.post('/pos/checkout', 'pos.checkout', loginRequired, async (req, res) => {
    const cart = getCart(req);
    const items = Object.entries(cart).flatMap(([pid, rawQuantity]) => {
      const productId = Number(pid);
      const quantity = Number(rawQuantity);
      return Number.isSafeInteger(productId) && productId > 0 && Number.isSafeInteger(quantity) && quantity > 0
        ? [{ product_id: productId, quantity }]
        : [];
    });
    if (items.length !== Object.keys(cart).length) {
      req.session.cart = Object.fromEntries(items.map((item) => [String(item.product_id), item.quantity]));
      flash(req, 'error', 'The cart contained an invalid item. Please review the cart before checkout.');
      return res.redirect('/pos');
    }
    if (!items.length) {
      flash(req, 'error', 'The cart is empty. Add products from the list.');
      return res.redirect('/pos');
    }

    let fulfillmentType = String(req.body.fulfillment_type || 'Walk-in');

    if (fulfillmentType === 'Online') fulfillmentType = 'Delivery'; 

    const paymentMethod = String(req.body.payment_method || 'Cash');
    const customerName = String(req.body.customer_name || '').trim() || null;
    const customerContact = String(req.body.customer_contact || '').trim() || null;
    const deliveryAddress = String(req.body.delivery_address || '').trim() || null;

    try {
      const result = await db.callProcedure(
        'sp_create_sale',
        req.session.user_id,
        fulfillmentType,
        paymentMethod,
        customerName,
        customerContact,
        deliveryAddress,
        JSON.stringify(items),
        null, // INOUT p_sale_id
      );
      const saleId = result?.p_sale_id ?? null;
      req.session.cart = {};
      flash(req, 'success', 'Sale saved.');
      return saleId ? res.redirect(`/orders/${saleId}`) : res.redirect('/orders');
    } catch (error) {
      flash(req, 'error', error.message);
      return res.redirect('/pos');
    }
  });
}
