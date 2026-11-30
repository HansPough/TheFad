-- =====================================================================
--  THE FAD DATABASE  -  STORED ROUTINES
--  Assigned to : Louisse Nicolette Rivera
--  Table(s)    : INVENTORY_LOGS
-- =====================================================================
--
--  Run AFTER thefad_setup.sql (the tables must already exist).
--  Safe to run again: routines use CREATE OR REPLACE.
--  Two routines changed their inputs, so the old version is dropped first.
--
--  OPERATION MAP (what each CRUD operation calls)
--  -------------------------------------------------------------------
--  [CREATE] INVENTORY_LOGS: Add Inventory Log  ->  fn_apply_stock_change,
--      used by sp_stock_in, sp_stock_out, sp_adjust_stock (and by
--      sales/refunds)
--  [READ] INVENTORY_LOGS: View Inventory Logs  ->  fn_inventory_history
--      (filters: product, type, staff, date range)
--
--  NOTE: Delete Inventory Log: not applied, by decision.
--  NOTE: Update Inventory Log: not built yet. Pending decision; stock
--        corrections currently go through sp_adjust_stock, which adds a new
--        ADJUSTMENT entry instead of rewriting history.
--

-- =====================================================================
--  MAIN ROUTINES
-- =====================================================================

-- ---------------------------------------------------------------------
-- sp_stock_in   [main]
-- Adds stock (quantity must be at least 1) and logs it as an IN movement.
-- Returns the new balance.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_stock_in(
    IN p_user_id integer,
    IN p_product_id integer,
    IN p_quantity integer,
    INOUT p_balance integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Quantity to add must be at least 1.';
    END IF;
    p_balance := thefad.fn_apply_stock_change(p_product_id, p_user_id, 'IN', p_quantity);
END;
$$;

-- ---------------------------------------------------------------------
-- sp_stock_out   [main]
-- Removes stock manually (quantity at least 1) and logs it as an OUT
-- movement. Cannot go below zero. Returns the new balance.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_stock_out(
    IN p_user_id integer,
    IN p_product_id integer,
    IN p_quantity integer,
    INOUT p_balance integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Quantity to remove must be at least 1.';
    END IF;
    p_balance := thefad.fn_apply_stock_change(p_product_id, p_user_id, 'OUT', -p_quantity);
END;
$$;

-- ---------------------------------------------------------------------
-- sp_adjust_stock   [main]
-- Stock-take correction. The caller gives the counted quantity; the
-- procedure works out the difference and logs it as an ADJUSTMENT. Errors
-- if the count is negative or equals the current stock. Returns the new
-- balance.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_adjust_stock(
    IN p_user_id integer,
    IN p_product_id integer,
    IN p_new_count integer,
    INOUT p_balance integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_stock INT;
BEGIN
    IF p_new_count IS NULL OR p_new_count < 0 THEN
        RAISE EXCEPTION 'Counted stock cannot be negative.';
    END IF;
    SELECT pr.current_stock INTO v_stock FROM thefad.product pr WHERE pr.product_id = p_product_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found.';
    END IF;
    IF p_new_count = v_stock THEN
        RAISE EXCEPTION 'Stock is already %. Nothing to adjust.', v_stock;
    END IF;
    p_balance := thefad.fn_apply_stock_change(p_product_id, p_user_id, 'ADJUSTMENT', p_new_count - v_stock);
END;
$$;

-- ---------------------------------------------------------------------
-- fn_inventory_history   [main]
-- The stock movement log, newest first (default limit 100). Shows the
-- movement type (IN, OUT, ADJUSTMENT or RETURN), quantity changed, balance
-- after, linked sale and staff name.
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS thefad.fn_inventory_history(integer, integer);
CREATE OR REPLACE FUNCTION thefad.fn_inventory_history(
    p_product_id integer DEFAULT NULL::integer,
    p_limit integer DEFAULT 100,
    p_type character varying DEFAULT NULL::character varying,
    p_user_id integer DEFAULT NULL::integer,
    p_start date DEFAULT NULL::date,
    p_end date DEFAULT NULL::date
) RETURNS TABLE(
    log_id integer,
    logged_at timestamp without time zone,
    product_id integer,
    product_name character varying,
    transaction_type character varying,
    quantity_changed integer,
    balance_after integer,
    sale_id integer,
    staff_name text
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
DECLARE
    v_type VARCHAR := NULLIF(upper(trim(p_type)), '');
BEGIN
    IF v_type IS NOT NULL AND v_type NOT IN ('IN', 'OUT', 'ADJUSTMENT', 'RETURN') THEN
        RAISE EXCEPTION 'Transaction type must be IN, OUT, ADJUSTMENT or RETURN.';
    END IF;
    IF p_start IS NOT NULL AND p_end IS NOT NULL AND p_end < p_start THEN
        RAISE EXCEPTION 'End date cannot be before the start date.';
    END IF;
    RETURN QUERY
    SELECT l.log_id, l.logged_at, l.product_id, p.display_name, l.transaction_type,
           l.quantity_changed, l.balance_after, l.sale_id, u.first_name || ' ' || u.last_name
      FROM thefad.inventory_logs l
      JOIN thefad.product p ON p.product_id = l.product_id
      JOIN thefad.users u ON u.user_id = l.user_id
     WHERE (p_product_id IS NULL OR l.product_id = p_product_id)
       AND (v_type IS NULL OR l.transaction_type = v_type)
       AND (p_user_id IS NULL OR l.user_id = p_user_id)
       AND (p_start IS NULL OR l.logged_at >= p_start)
       AND (p_end IS NULL OR l.logged_at < p_end + 1)
     ORDER BY l.logged_at DESC, l.log_id DESC
     LIMIT p_limit;
END;
$$;

-- =====================================================================
--  SUPPORTING ROUTINES (used by the main ones or by the app)
-- =====================================================================

-- ---------------------------------------------------------------------
-- fn_apply_stock_change   [supporting]
-- Internal helper. Every change to stock goes through here, so stock and
-- the inventory log can never disagree. It writes data, so it is not a
-- read-only query.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_apply_stock_change(
    p_product_id integer,
    p_user_id integer,
    p_type character varying,
    p_delta integer,
    p_sale_id integer DEFAULT NULL::integer
) RETURNS integer
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_stock INT;
    v_name  VARCHAR;
    v_new   INT;
BEGIN
    IF p_delta = 0 THEN
        RAISE EXCEPTION 'Quantity cannot be zero.';
    END IF;
    SELECT pr.current_stock, pr.display_name INTO v_stock, v_name
      FROM thefad.product pr WHERE pr.product_id = p_product_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found.';
    END IF;
    v_new := v_stock + p_delta;
    IF v_new < 0 THEN
        RAISE EXCEPTION 'Not enough stock for %: % in stock, % needed.', v_name, v_stock, -p_delta;
    END IF;
    PERFORM set_config('app.stock_receipt', COALESCE(p_sale_id::text, ''), true);
    UPDATE thefad.product SET current_stock = v_new WHERE product_id = p_product_id;
    INSERT INTO thefad.inventory_logs (product_id, sale_id, user_id, transaction_type, quantity_changed, balance_after)
    VALUES (p_product_id, p_sale_id, p_user_id, p_type, p_delta, v_new);
    PERFORM set_config('app.stock_receipt', '', true);
    RETURN v_new;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_list_inventory   [supporting]
-- Stock list with search (by name or exact product ID), an optional low-
-- stock-only filter and a threshold (default 5). Each row has an is_low
-- flag. Lowest stock is listed first.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_list_inventory(
    p_search text DEFAULT NULL::text,
    p_low_only boolean DEFAULT false,
    p_threshold integer DEFAULT 5
) RETURNS TABLE(
    product_id integer,
    product_name character varying,
    category_name character varying,
    current_stock integer,
    is_active boolean,
    is_low boolean
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT p.product_id, p.display_name, c.category_name, p.current_stock, p.is_active,
           (p.current_stock <= p_threshold)
      FROM thefad.product p
      JOIN thefad.category c ON c.category_id = p.category_id
     WHERE (p_search IS NULL OR p.display_name ILIKE '%' || p_search || '%'
            OR p.product_id::text = btrim(p_search))
       AND (NOT p_low_only OR p.current_stock <= p_threshold)
     ORDER BY (p.current_stock <= p_threshold) DESC, p.current_stock, p.display_name;
END;
$$;
