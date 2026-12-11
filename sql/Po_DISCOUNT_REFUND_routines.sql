-- =====================================================================
--  THE FAD DATABASE  -  STORED ROUTINES
--  Assigned to : Hans Po
--  Table(s)    : DISCOUNT, REFUND
-- =====================================================================
--
--  Run AFTER thefad_setup.sql (the tables must already exist).
--  Safe to run again: routines use CREATE OR REPLACE.
--  Two routines changed their inputs, so the old version is dropped first.
--
--  OPERATION MAP (what each CRUD operation calls)
--  -------------------------------------------------------------------
--  [CREATE] DISCOUNT: Create Discount  ->  sp_create_discount
--  [UPDATE] DISCOUNT: Update Discount Details  ->  sp_update_discount
--  [READ] DISCOUNT: View Discount  ->  fn_list_discounts (and fn_get_discount
--      for one promo)
--  [DELETE] DISCOUNT: Deactivate Discount  ->  sp_delete_unused_discount
--      (sets is_archived = true; keeps the row and sale history)
--  [CREATE] REFUND: Process Refund  ->  sp_process_refund
--  [READ] REFUND: View Refunds  ->  fn_list_refunds  (by date range)
--  [READ] REFUND: View Refund Report by Date  ->  fn_refund_report
--
--  NOTE: fn_list_refunds works by date range. To see the refunds of one
--        order, use fn_sale_items (Pono), which shows the refunded quantity
--        per item.
--

-- =====================================================================
--  PREPARE (only matters on an older database; safe to repeat)
-- =====================================================================
ALTER TABLE thefad.discount ADD COLUMN IF NOT EXISTS is_archived BOOLEAN NOT NULL DEFAULT FALSE;

-- =====================================================================
--  MAIN ROUTINES
-- =====================================================================

-- ---------------------------------------------------------------------
-- sp_create_discount   [main]
-- Creates a promo and optionally applies it straight away. Returns the new
-- discount ID.
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS thefad.sp_create_discount(character varying, integer, date, date, character varying, integer, integer);
DROP PROCEDURE IF EXISTS thefad.sp_create_discount(character varying, integer, date, date, character varying, integer, integer, integer);
CREATE OR REPLACE PROCEDURE thefad.sp_create_discount(
    IN p_name character varying,
    IN p_percent integer,
    IN p_start date,
    IN p_end date,
    IN p_scope character varying,
    IN p_product_id integer,
    IN p_category_id integer,
    INOUT p_discount_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE v_applied INT;
BEGIN
    IF COALESCE(length(trim(p_name)),0)=0 THEN RAISE EXCEPTION 'Promo name is required.'; END IF;
    IF p_percent IS NULL OR p_percent NOT BETWEEN 1 AND 99 THEN RAISE EXCEPTION 'Discount must be 1–99 percent.'; END IF;
    IF p_start IS NULL OR p_end IS NULL OR p_end < p_start THEN RAISE EXCEPTION 'Choose a valid date range.'; END IF;
    IF p_scope IS NULL OR p_scope NOT IN ('NONE','STORE','PRODUCT','CATEGORY') THEN RAISE EXCEPTION 'Choose a valid promo scope.'; END IF;
    INSERT INTO discount(discount_name,discount_percentage,start_date,end_date) VALUES(trim(p_name),p_percent,p_start,p_end) RETURNING discount_id INTO p_discount_id;
    IF p_scope <> 'NONE' THEN CALL sp_apply_discount(p_discount_id,p_scope,p_product_id,p_category_id,v_applied); END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_update_discount   [main]
-- Edits a promo or ends it now. Returns how many products were updated
-- (p_updated). Ending a promo keeps its product links, so editing the
-- dates later restores the same coverage.
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS thefad.sp_update_discount(integer, character varying, integer, date, date, boolean, integer);
CREATE OR REPLACE PROCEDURE thefad.sp_update_discount(
    IN p_discount_id integer,
    IN p_name character varying,
    IN p_percent integer,
    IN p_start date,
    IN p_end date,
    IN p_end_now boolean,
    INOUT p_updated integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE v_d discount%ROWTYPE;
BEGIN
    SELECT * INTO v_d FROM discount WHERE discount_id=p_discount_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Promo not found.'; END IF;
    IF v_d.is_archived THEN RAISE EXCEPTION 'This promo was archived.'; END IF;
    IF p_end_now THEN
        -- end_date is inclusive; yesterday ends an active promo immediately.
        UPDATE discount SET end_date=GREATEST(start_date,CURRENT_DATE-1) WHERE discount_id=p_discount_id;
        -- Keep the links (unlike the old unlink behaviour) so editing the dates later restores coverage.
        UPDATE product SET current_price=base_price WHERE discount_id=p_discount_id;
        -- For future campaigns, move the entire interval to yesterday to ensure it cannot reactivate.
        IF v_d.start_date >= CURRENT_DATE THEN UPDATE discount SET start_date=CURRENT_DATE-1,end_date=CURRENT_DATE-1 WHERE discount_id=p_discount_id; END IF;
    ELSE
        IF COALESCE(length(trim(p_name)),0)=0 OR p_percent IS NULL OR p_percent NOT BETWEEN 1 AND 99
           OR p_start IS NULL OR p_end IS NULL OR p_end < p_start THEN RAISE EXCEPTION 'Enter a name, 1–99 percent, and a valid date range.'; END IF;
        UPDATE discount SET discount_name=trim(p_name),discount_percentage=p_percent,start_date=p_start,end_date=p_end WHERE discount_id=p_discount_id;
        UPDATE product SET current_price=CASE WHEN CURRENT_DATE BETWEEN p_start AND p_end
                                              THEN GREATEST(0.01, round(base_price*(1-p_percent/100.0),2))
                                              ELSE base_price END
         WHERE discount_id=p_discount_id;
    END IF;
    GET DIAGNOSTICS p_updated=ROW_COUNT;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_list_discounts   [main]
-- Lists all promos with a computed status (Upcoming, Active or Ended), the
-- number of linked products and a comma-separated list of their names.
-- Active promos come first, then Upcoming, then Ended.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_list_discounts(
) RETURNS TABLE(
    discount_id integer,
    discount_name character varying,
    discount_percentage integer,
    start_date date,
    end_date date,
    status text,
    products_linked bigint,
    linked_products text
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT d.discount_id, d.discount_name, d.discount_percentage, d.start_date, d.end_date,
           CASE WHEN CURRENT_DATE < d.start_date THEN 'Upcoming'
                WHEN CURRENT_DATE > d.end_date THEN 'Ended' ELSE 'Active' END,
           COUNT(p.product_id),
           string_agg(p.display_name, ', ' ORDER BY p.display_name)
      FROM thefad.discount d
      LEFT JOIN thefad.product p ON p.discount_id = d.discount_id
     WHERE NOT d.is_archived
     GROUP BY d.discount_id, d.discount_name, d.discount_percentage, d.start_date, d.end_date
     ORDER BY CASE WHEN CURRENT_DATE BETWEEN d.start_date AND d.end_date THEN 0
                   WHEN CURRENT_DATE < d.start_date THEN 1 ELSE 2 END,
              d.start_date DESC, d.discount_id DESC;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_list_deactivated_discounts   [supporting]
-- Lists promos that were deactivated (is_archived = true). Deactivation
-- unlinks their products, so the item count is zero; the row is kept for
-- history and shown on the admin Deactivated tab.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_list_deactivated_discounts(
) RETURNS TABLE(
    discount_id integer,
    discount_name character varying,
    discount_percentage integer,
    start_date date,
    end_date date,
    status text,
    products_linked bigint,
    linked_products text
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT d.discount_id, d.discount_name, d.discount_percentage, d.start_date, d.end_date,
           'Deactivated'::text, 0::bigint, NULL::text
      FROM thefad.discount d
     WHERE d.is_archived
     ORDER BY d.end_date DESC, d.discount_id DESC;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_delete_unused_discount   [main]
-- Deactivates a promo (soft delete: sets is_archived = true). Unlinks it from
-- products and restores their base prices; the promo row and any sale history
-- that references it are kept.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_delete_unused_discount(
    IN p_discount_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE v_d discount%ROWTYPE;
BEGIN
    SELECT * INTO v_d FROM discount WHERE discount_id=p_discount_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Promo not found.'; END IF;
    IF CURRENT_DATE BETWEEN v_d.start_date AND v_d.end_date
       AND EXISTS (SELECT 1 FROM product WHERE discount_id=p_discount_id) THEN
        RAISE EXCEPTION 'End this active promo or unlink its products before deactivating.';
    END IF;
    UPDATE product SET discount_id=NULL,current_price=base_price WHERE discount_id=p_discount_id;
    UPDATE discount SET is_archived=TRUE WHERE discount_id=p_discount_id;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_restore_discount   [supporting]
-- Reactivates a deactivated promo (sets is_archived = false) so it returns
-- to the main Promos list and can be extended or re-applied.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_restore_discount(
    IN p_discount_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE v_archived BOOLEAN;
BEGIN
    SELECT is_archived INTO v_archived FROM thefad.discount WHERE discount_id=p_discount_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Promo not found.'; END IF;
    IF NOT v_archived THEN RAISE EXCEPTION 'This promo is already active in the main list.'; END IF;
    UPDATE thefad.discount SET is_archived=FALSE WHERE discount_id=p_discount_id;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_process_refund   [main]
-- Refunds part or all of one line of a completed order. Returns the refund
-- ID.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_process_refund(
    IN p_user_id integer,
    IN p_sale_id integer,
    IN p_item_id integer,
    IN p_quantity integer,
    IN p_reason text,
    IN p_method character varying,
    INOUT p_refund_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_status    VARCHAR;
    v_item      thefad.sale_item%ROWTYPE;
    v_refunded  INT;
    v_open      INT;
BEGIN
    IF p_method NOT IN ('Cash', 'GCash') THEN
        RAISE EXCEPTION 'Choose Cash or GCash for the refund.';
    END IF;
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Refund quantity must be at least 1.';
    END IF;

    SELECT s.order_status INTO v_status FROM thefad.sales s WHERE s.sale_id = p_sale_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Order not found.';
    END IF;
    IF v_status NOT IN ('Completed', 'Partially_Refunded') THEN
        RAISE EXCEPTION 'Only completed orders can be refunded (this one is %).', v_status;
    END IF;

    SELECT * INTO v_item FROM thefad.sale_item WHERE item_id = p_item_id AND sale_id = p_sale_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'That item is not part of this order.';
    END IF;

    SELECT COALESCE(SUM(r.quantity_refunded), 0) INTO v_refunded FROM thefad.refund r WHERE r.item_id = p_item_id;
    IF p_quantity > v_item.quantity - v_refunded THEN
        RAISE EXCEPTION 'Only % unit(s) of this item can still be refunded.', v_item.quantity - v_refunded;
    END IF;

    INSERT INTO thefad.refund (sale_id, item_id, quantity_refunded, refund_amount, reason, refund_method, processed_by)
    VALUES (p_sale_id, p_item_id, p_quantity, ROUND(v_item.unit_price_at_sale * p_quantity, 2),
            NULLIF(trim(p_reason), ''), p_method, p_user_id)
    RETURNING refund_id INTO p_refund_id;

    PERFORM thefad.fn_apply_stock_change(v_item.product_id, p_user_id, 'RETURN', p_quantity, p_sale_id);

    SELECT COUNT(*) INTO v_open
      FROM thefad.sale_item si
     WHERE si.sale_id = p_sale_id
       AND si.quantity > COALESCE((SELECT SUM(r.quantity_refunded) FROM thefad.refund r WHERE r.item_id = si.item_id), 0);

    UPDATE thefad.sales
       SET order_status = CASE WHEN v_open = 0 THEN 'Refunded' ELSE 'Partially_Refunded' END
     WHERE sale_id = p_sale_id;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_list_refunds   [main]
-- Refunds within a date range with product, quantity, amount, method (Cash
-- or GCash), reason and the staff member who processed them. Newest first.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_list_refunds(
    p_start date,
    p_end date
) RETURNS TABLE(
    refund_id integer,
    refund_date timestamp without time zone,
    sale_id integer,
    product_name character varying,
    quantity_refunded integer,
    refund_amount numeric,
    refund_method character varying,
    reason text,
    processed_by text
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT r.refund_id, r.refund_date, r.sale_id, p.display_name, r.quantity_refunded, r.refund_amount,
           r.refund_method, r.reason, u.first_name || ' ' || u.last_name
      FROM thefad.refund r
      LEFT JOIN thefad.sale_item si ON si.item_id = r.item_id
      LEFT JOIN thefad.product p ON p.product_id = si.product_id
      JOIN thefad.users u ON u.user_id = r.processed_by
     WHERE r.refund_date >= p_start AND r.refund_date < (p_end + 1)
     ORDER BY r.refund_date DESC, r.refund_id DESC;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_refund_report   [main]
-- Refund summary for a date range, one row per refund method that has
-- refunds in the range, plus a TOTAL row.
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS thefad.fn_refund_report(date, date);
CREATE OR REPLACE FUNCTION thefad.fn_refund_report(
    p_start date,
    p_end date
) RETURNS TABLE(
    refund_method character varying,
    refund_count bigint,
    units_refunded bigint,
    total_refunded numeric,
    gross_sales numeric,
    net_sales numeric
)
    LANGUAGE sql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
    WITH refunds AS (
      SELECT r.refund_method,count(*) n,sum(r.quantity_refunded)::BIGINT units,sum(r.refund_amount) amount
      FROM refund r WHERE r.refund_date >= p_start AND r.refund_date < p_end+1 GROUP BY r.refund_method
    ), gross AS (
      SELECT COALESCE(sum(s.total_amount),0) amount FROM sales s WHERE s.sale_date >= p_start AND s.sale_date < p_end+1
        AND s.order_status IN ('Completed','Refunded','Partially_Refunded')
    ) SELECT refund_method,n,units,amount,NULL::NUMERIC,NULL::NUMERIC FROM refunds
      UNION ALL SELECT 'TOTAL'::VARCHAR,COALESCE(sum(n),0)::BIGINT,COALESCE(sum(units),0)::BIGINT,
        COALESCE(sum(amount),0),(SELECT amount FROM gross),(SELECT amount FROM gross)-COALESCE(sum(amount),0) FROM refunds;
$$;

-- =====================================================================
--  SUPPORTING ROUTINES (used by the main ones or by the app)
-- =====================================================================

-- ---------------------------------------------------------------------
-- fn_get_discount   [supporting]
-- Returns one promo by ID with its computed status (Upcoming, Active or
-- Ended).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_get_discount(
    p_discount_id integer
) RETURNS TABLE(
    discount_id integer,
    discount_name character varying,
    discount_percentage integer,
    start_date date,
    end_date date,
    status text
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT d.discount_id, d.discount_name, d.discount_percentage, d.start_date, d.end_date,
           CASE WHEN CURRENT_DATE < d.start_date THEN 'Upcoming'
                WHEN CURRENT_DATE > d.end_date THEN 'Ended' ELSE 'Active' END
      FROM thefad.discount d WHERE d.discount_id = p_discount_id AND NOT d.is_archived;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_get_deactivated_discount   [supporting]
-- Returns one deactivated promo by ID so its detail page stays readable.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_get_deactivated_discount(
    p_discount_id integer
) RETURNS TABLE(
    discount_id integer,
    discount_name character varying,
    discount_percentage integer,
    start_date date,
    end_date date,
    status text
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT d.discount_id, d.discount_name, d.discount_percentage, d.start_date, d.end_date,
           'Deactivated'::text
      FROM thefad.discount d WHERE d.discount_id = p_discount_id AND d.is_archived;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_discount_products   [supporting]
-- Lists the product variants linked to one promo, with base price and
-- current (discounted) price.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_discount_products(
    p_discount_id integer
) RETURNS TABLE(
    product_id integer,
    product_name character varying,
    base_price numeric,
    current_price numeric
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT p.product_id, p.display_name, p.base_price, p.current_price
      FROM thefad.product p WHERE p.discount_id = p_discount_id ORDER BY p.display_name;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_discount_product_names   [supporting]
-- Lists the product names linked to one promo and how many variants of each
-- are linked.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_discount_product_names(
    p_discount_id integer
) RETURNS TABLE(
    product_name character varying,
    variants bigint
)
    LANGUAGE sql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
    SELECT p.product_name, count(*)::BIGINT
      FROM thefad.product p
     WHERE p.discount_id = p_discount_id
     GROUP BY p.product_name
     ORDER BY p.product_name;
$$;

-- ---------------------------------------------------------------------
-- sp_apply_discount   [supporting]
-- Attaches an existing promo to products. Scope PRODUCT applies to every
-- variant of the chosen product (same name and category); STORE applies to
-- everything. Returns the number of rows updated.
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS thefad.sp_apply_discount(integer, character varying, integer, integer);
DROP PROCEDURE IF EXISTS thefad.sp_apply_discount(integer, character varying, integer, integer, integer);
CREATE OR REPLACE PROCEDURE thefad.sp_apply_discount(
    IN p_discount_id integer,
    IN p_scope character varying,
    IN p_product_id integer,
    IN p_category_id integer,
    INOUT p_products_updated integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_d     thefad.discount%ROWTYPE;
    v_scope VARCHAR := UPPER(COALESCE(TRIM(p_scope), ''));
    v_name  VARCHAR;
    v_cat   INT;
BEGIN
    SELECT * INTO v_d FROM thefad.discount WHERE discount_id = p_discount_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Promo not found.';
    END IF;
    IF v_d.is_archived THEN
        RAISE EXCEPTION 'This promo was archived and cannot be applied.';
    END IF;
    IF v_d.end_date < CURRENT_DATE THEN
        RAISE EXCEPTION 'This promo has already ended, so it cannot be applied to products.';
    END IF;
    IF v_d.discount_percentage >= 100 THEN
        RAISE EXCEPTION 'A 100 percent promo would make the price zero.';
    END IF;
    IF v_scope = 'PRODUCT' THEN
        SELECT pr.product_name, pr.category_id INTO v_name, v_cat
          FROM thefad.product pr WHERE pr.product_id = p_product_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Choose a product.';
        END IF;
        UPDATE thefad.product
           SET discount_id = v_d.discount_id,
               current_price = GREATEST(0.01, ROUND(base_price * (100 - v_d.discount_percentage) / 100.0, 2))
         WHERE product_name = v_name AND category_id = v_cat;
    ELSIF v_scope = 'CATEGORY' THEN
        IF p_category_id IS NULL OR NOT EXISTS (SELECT 1 FROM thefad.category WHERE category_id = p_category_id) THEN
            RAISE EXCEPTION 'Choose a valid category.';
        END IF;
        UPDATE thefad.product
           SET discount_id = v_d.discount_id,
               current_price = GREATEST(0.01, ROUND(base_price * (100 - v_d.discount_percentage) / 100.0, 2))
         WHERE category_id = p_category_id;
    ELSIF v_scope = 'STORE' THEN
        UPDATE thefad.product
           SET discount_id = v_d.discount_id,
               current_price = GREATEST(0.01, ROUND(base_price * (100 - v_d.discount_percentage) / 100.0, 2));
    ELSE
        RAISE EXCEPTION 'Choose one product, one category, or the whole store.';
    END IF;
    GET DIAGNOSTICS p_products_updated = ROW_COUNT;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_clear_product_discount   [supporting]
-- Removes any promo from a product (all variants with the same name and
-- category) and resets the price to base price.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_clear_product_discount(
    IN p_product_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_name VARCHAR;
    v_cat  INT;
BEGIN
    SELECT pr.product_name, pr.category_id INTO v_name, v_cat
      FROM thefad.product pr WHERE pr.product_id = p_product_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found.';
    END IF;
    UPDATE thefad.product SET discount_id = NULL, current_price = base_price
     WHERE product_name = v_name AND category_id = v_cat;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_expire_promos   [supporting]
-- Housekeeping. Resets the price of every product whose promo ended before
-- today back to base price, but keeps the promo link so editing the promo's
-- dates later restores its coverage. Returns the number of rows cleared.
-- Nothing in this file schedules it, so something outside the database has
-- to call it.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_expire_promos(
    INOUT p_cleared integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    UPDATE thefad.product p
       SET current_price = p.base_price
      FROM thefad.discount d
     WHERE d.discount_id = p.discount_id AND d.end_date < CURRENT_DATE;
    GET DIAGNOSTICS p_cleared = ROW_COUNT;
END;
$$;
