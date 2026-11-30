-- =====================================================================
--  THE FAD DATABASE  -  STORED ROUTINES
--  Assigned to : Adrian Pono
--  Table(s)    : SALES, SALE_ITEM
-- =====================================================================
--
--  Run AFTER thefad_setup.sql (the tables must already exist).
--  Safe to run again: routines use CREATE OR REPLACE.
--
--  OPERATION MAP (what each CRUD operation calls)
--  -------------------------------------------------------------------
--  [CREATE] SALES: Add Sales  ->  sp_create_sale  (also creates the SALE_ITEM
--      lines and deducts stock)
--  [READ] SALES: View Sales for Admin  ->  fn_list_sales
--  [READ] SALES: Detailed View of a Sale  ->  fn_get_sale + fn_sale_items
--  [UPDATE] SALES: Update Order Status and Rider Details  ->
--      sp_update_order_status
--  [CREATE] SALE_ITEM: Add Sale Items  ->  done inside sp_create_sale
--  [READ] SALE_ITEM: Read Sale Items  ->  fn_sale_items  (one sale at a time)
--  [READ] SALE_ITEM: Item Performance and Summary  ->  fn_top_products
--

-- =====================================================================
--  MAIN ROUTINES
-- =====================================================================

-- ---------------------------------------------------------------------
-- sp_create_sale   [main]
-- Creates a complete sale in one transaction: header, lines and stock
-- deduction. Returns the new sale ID. The cart arrives as a JSON array of
-- {product_id, quantity}.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_create_sale(
    IN p_user_id integer,
    IN p_fulfillment_type character varying,
    IN p_payment_method character varying,
    IN p_customer_name character varying,
    IN p_customer_contact character varying,
    IN p_delivery_address character varying,
    IN p_items jsonb,
    INOUT p_sale_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_item     RECORD;
    v_expected INT;
    v_found    INT;
    v_subtotal NUMERIC;
    v_total    NUMERIC;
    v_status   VARCHAR;
    v_base     NUMERIC;
    v_price    NUMERIC;
    v_disc     INT;
BEGIN
    IF p_fulfillment_type NOT IN ('Walk-in', 'Delivery') THEN
        RAISE EXCEPTION 'Choose Walk-in or Delivery.';
    END IF;
    IF p_payment_method NOT IN ('Cash', 'GCash') THEN
        RAISE EXCEPTION 'Choose Cash or GCash.';
    END IF;
    IF p_fulfillment_type = 'Delivery'
       AND (COALESCE(trim(p_customer_name), '') = '' OR COALESCE(trim(p_customer_contact), '') = ''
            OR COALESCE(trim(p_delivery_address), '') = '') THEN
        RAISE EXCEPTION 'Delivery orders need the customer name, contact number and address.';
    END IF;
    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'Add at least one item to the cart.';
    END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_items) e
                WHERE (e->>'product_id') IS NULL OR COALESCE((e->>'quantity')::INT, 0) <= 0) THEN
        RAISE EXCEPTION 'Every item needs a product and a quantity of at least 1.';
    END IF;

    -- Lock all cart products before reading prices and computing totals.
    PERFORM p.product_id FROM thefad.product p
      WHERE p.product_id IN (SELECT (e->>'product_id')::INT FROM jsonb_array_elements(p_items) e)
      ORDER BY p.product_id FOR UPDATE;

    SELECT COUNT(*), COALESCE(SUM(p.base_price * i.quantity), 0),
           COALESCE(SUM(thefad.fn_effective_price(i.product_id) * i.quantity), 0)
      INTO v_found, v_subtotal, v_total
      FROM (SELECT (e->>'product_id')::INT AS product_id, SUM((e->>'quantity')::INT)::INT AS quantity
              FROM jsonb_array_elements(p_items) e GROUP BY 1) i
      JOIN thefad.product p ON p.product_id = i.product_id AND p.is_active;

    SELECT COUNT(DISTINCT (e->>'product_id')::INT) INTO v_expected FROM jsonb_array_elements(p_items) e;
    IF v_found <> v_expected THEN
        RAISE EXCEPTION 'A product in the cart is no longer available. Remove it and try again.';
    END IF;

    v_status := CASE WHEN p_fulfillment_type = 'Walk-in' THEN 'Completed' ELSE 'Pending' END;
    INSERT INTO thefad.sales (user_id, fulfillment_type, customer_name, customer_contact, delivery_address,
                              subtotal, discount_amount, total_amount, payment_method, order_status)
    VALUES (p_user_id, p_fulfillment_type, NULLIF(trim(p_customer_name), ''), NULLIF(trim(p_customer_contact), ''),
            NULLIF(trim(p_delivery_address), ''), v_subtotal, v_subtotal - v_total, v_total,
            p_payment_method, v_status)
    RETURNING sale_id INTO p_sale_id;

    -- lowest product id first, so two cashiers never lock products in opposite order
    FOR v_item IN
        SELECT (e->>'product_id')::INT AS product_id, SUM((e->>'quantity')::INT)::INT AS quantity
          FROM jsonb_array_elements(p_items) e GROUP BY 1 ORDER BY 1
    LOOP
        SELECT p.base_price, thefad.fn_effective_price(p.product_id), d.discount_id
          INTO v_base, v_price, v_disc
          FROM thefad.product p
          LEFT JOIN thefad.discount d
                 ON d.discount_id = p.discount_id AND CURRENT_DATE BETWEEN d.start_date AND d.end_date
         WHERE p.product_id = v_item.product_id;

        INSERT INTO thefad.sale_item (sale_id, product_id, discount_id, quantity, base_price, unit_price_at_sale)
        VALUES (p_sale_id, v_item.product_id, v_disc, v_item.quantity, v_base, v_price);

        PERFORM thefad.fn_apply_stock_change(v_item.product_id, p_user_id, 'OUT', -v_item.quantity, p_sale_id);
    END LOOP;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_list_sales   [main]
-- Sales within a date range, optionally filtered by order status. Each row
-- has the cashier, customer, payment method, total and the number of units
-- on the order. Newest first.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_list_sales(
    p_start date,
    p_end date,
    p_status character varying DEFAULT NULL::character varying
) RETURNS TABLE(
    sale_id integer,
    sale_date timestamp without time zone,
    cashier text,
    fulfillment_type character varying,
    customer_name character varying,
    payment_method character varying,
    total_amount numeric,
    order_status character varying,
    item_count bigint
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT s.sale_id, s.sale_date, u.first_name || ' ' || u.last_name, s.fulfillment_type,
           s.customer_name, s.payment_method, s.total_amount, s.order_status,
           (SELECT COALESCE(SUM(si.quantity), 0) FROM thefad.sale_item si WHERE si.sale_id = s.sale_id)
      FROM thefad.sales s
      JOIN thefad.users u ON u.user_id = s.user_id
     WHERE s.sale_date >= p_start AND s.sale_date < (p_end + 1)
       AND (p_status IS NULL OR s.order_status = p_status)
     ORDER BY s.sale_date DESC, s.sale_id DESC;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_get_sale   [main]
-- Returns the header of one sale: cashier name, customer and delivery
-- details, subtotal, discount, total, payment method, status and rider
-- details.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_get_sale(
    p_sale_id integer
) RETURNS TABLE(
    sale_id integer,
    user_id integer,
    cashier text,
    sale_date timestamp without time zone,
    fulfillment_type character varying,
    customer_name character varying,
    customer_contact character varying,
    delivery_address character varying,
    subtotal numeric,
    discount_amount numeric,
    total_amount numeric,
    payment_method character varying,
    order_status character varying,
    rider_service character varying,
    rider_contact character varying
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT s.sale_id, s.user_id, u.first_name || ' ' || u.last_name, s.sale_date, s.fulfillment_type,
           s.customer_name, s.customer_contact, s.delivery_address, s.subtotal, s.discount_amount,
           s.total_amount, s.payment_method, s.order_status, s.rider_service, s.rider_contact
      FROM thefad.sales s JOIN thefad.users u ON u.user_id = s.user_id
     WHERE s.sale_id = p_sale_id;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_update_order_status   [main]
-- Moves a delivery order through its life cycle.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_update_order_status(
    IN p_user_id integer,
    IN p_sale_id integer,
    IN p_new_status character varying,
    IN p_rider_service character varying,
    IN p_rider_contact character varying
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_status VARCHAR;
    v_type   VARCHAR;
    v_item   RECORD;
BEGIN
    SELECT s.order_status, s.fulfillment_type INTO v_status, v_type
      FROM thefad.sales s WHERE s.sale_id = p_sale_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order not found.';
    END IF;

    IF p_new_status = 'Out_for_Delivery' AND v_status = 'Pending' AND v_type = 'Delivery' THEN
        IF COALESCE(trim(p_rider_service), '') = '' OR COALESCE(trim(p_rider_contact), '') = '' THEN
            RAISE EXCEPTION 'Enter the rider service and the rider contact number.';
        END IF;
        UPDATE thefad.sales
           SET order_status = 'Out_for_Delivery', rider_service = trim(p_rider_service),
               rider_contact = trim(p_rider_contact)
         WHERE sale_id = p_sale_id;
    ELSIF p_new_status = 'Completed' AND v_status = 'Out_for_Delivery' THEN
        UPDATE thefad.sales SET order_status = 'Completed' WHERE sale_id = p_sale_id;
    ELSIF p_new_status = 'Cancelled' AND v_status IN ('Pending', 'Out_for_Delivery') THEN
        UPDATE thefad.sales SET order_status = 'Cancelled' WHERE sale_id = p_sale_id;
        FOR v_item IN
            SELECT si.product_id, si.quantity FROM thefad.sale_item si
             WHERE si.sale_id = p_sale_id ORDER BY si.product_id
        LOOP
            PERFORM thefad.fn_apply_stock_change(v_item.product_id, p_user_id, 'RETURN', v_item.quantity, p_sale_id);
        END LOOP;
    ELSE
        RAISE EXCEPTION 'An order that is % cannot be changed to %.', v_status, p_new_status;
    END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_sale_items   [main]
-- Returns the lines of one sale: product, quantity, base price, price at
-- time of sale, line total, promo name and how many units have already been
-- refunded.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_sale_items(
    p_sale_id integer
) RETURNS TABLE(
    item_id integer,
    product_id integer,
    product_name character varying,
    quantity integer,
    base_price numeric,
    unit_price_at_sale numeric,
    line_total numeric,
    discount_name character varying,
    quantity_refunded bigint
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT si.item_id, si.product_id, p.display_name, si.quantity, si.base_price, si.unit_price_at_sale,
           si.unit_price_at_sale * si.quantity, d.discount_name,
           COALESCE((SELECT SUM(r.quantity_refunded) FROM thefad.refund r WHERE r.item_id = si.item_id), 0)
      FROM thefad.sale_item si
      JOIN thefad.product p ON p.product_id = si.product_id
      LEFT JOIN thefad.discount d ON d.discount_id = si.discount_id
     WHERE si.sale_id = p_sale_id
     ORDER BY si.item_id;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_top_products   [main]
-- Best sellers over the last N days (default 7), limited to the top N
-- (default 5). Sizes and colours are merged under the product name; ranked
-- by units sold, with revenue. Cancelled and Refunded orders are excluded.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_top_products(
    p_days integer DEFAULT 7,
    p_limit integer DEFAULT 5
) RETURNS TABLE(
    product_name character varying,
    units bigint,
    revenue numeric
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT p.product_name, SUM(si.quantity), SUM(si.unit_price_at_sale * si.quantity)
      FROM thefad.sale_item si
      JOIN thefad.sales s ON s.sale_id = si.sale_id
      JOIN thefad.product p ON p.product_id = si.product_id
     WHERE s.sale_date >= CURRENT_DATE - (p_days - 1)
       AND s.order_status NOT IN ('Cancelled', 'Refunded')
     GROUP BY p.product_name
     ORDER BY SUM(si.quantity) DESC, p.product_name
     LIMIT p_limit;
END;
$$;

-- =====================================================================
--  SUPPORTING ROUTINES (used by the main ones or by the app)
-- =====================================================================

-- ---------------------------------------------------------------------
-- fn_dashboard_summary   [supporting]
-- Returns one row of seven headline numbers for the home dashboard.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_dashboard_summary(
    p_threshold integer DEFAULT 5
) RETURNS TABLE(
    sales_today numeric,
    orders_today bigint,
    pending_deliveries bigint,
    low_stock bigint,
    active_promos bigint,
    refunds_today numeric,
    staff_clocked_in bigint
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    RETURN QUERY
    SELECT (SELECT COALESCE(SUM(s.total_amount), 0) FROM thefad.sales s
             WHERE s.sale_date::date = CURRENT_DATE AND s.order_status NOT IN ('Cancelled', 'Refunded')),
           (SELECT COUNT(*) FROM thefad.sales s
             WHERE s.sale_date::date = CURRENT_DATE AND s.order_status NOT IN ('Cancelled', 'Refunded')),
           (SELECT COUNT(*) FROM thefad.sales s WHERE s.order_status IN ('Pending', 'Out_for_Delivery')),
           (SELECT COUNT(*) FROM thefad.product p WHERE p.is_active AND p.current_stock <= p_threshold),
           (SELECT COUNT(*) FROM thefad.discount d WHERE CURRENT_DATE BETWEEN d.start_date AND d.end_date),
           (SELECT COALESCE(SUM(r.refund_amount), 0) FROM thefad.refund r WHERE r.refund_date::date = CURRENT_DATE),
           (SELECT COUNT(*) FROM thefad.daily_time_record t WHERE t.time_out IS NULL);
END;
$$;

-- ---------------------------------------------------------------------
-- fn_sales_by_day   [supporting]
-- Daily sales totals and order counts for the last N days (default 7), for
-- a trend chart. Days with no sales still appear with zeros; Cancelled and
-- Refunded orders are excluded.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_sales_by_day(
    p_days integer DEFAULT 7
) RETURNS TABLE(
    sale_day date,
    total_sales numeric,
    order_count bigint
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    RETURN QUERY
    SELECT g.d::date, COALESCE(SUM(s.total_amount), 0), COUNT(s.sale_id)
      FROM generate_series(CURRENT_DATE - (p_days - 1), CURRENT_DATE, INTERVAL '1 day') AS g(d)
      LEFT JOIN thefad.sales s
             ON s.sale_date::date = g.d::date AND s.order_status NOT IN ('Cancelled', 'Refunded')
     GROUP BY g.d
     ORDER BY g.d;
END;
$$;
