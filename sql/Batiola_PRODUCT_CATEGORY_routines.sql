-- =====================================================================
--  THE FAD DATABASE  -  STORED ROUTINES
--  Assigned to : Mark Laurence Batiola
--  Table(s)    : PRODUCT, CATEGORY
-- =====================================================================
--
--  Run AFTER thefad_setup.sql (the tables must already exist).
--  Safe to run again: routines use CREATE OR REPLACE.
--  Two routines changed their inputs, so the old version is dropped first.
--
--  OPERATION MAP (what each CRUD operation calls)
--  -------------------------------------------------------------------
--  [CREATE] PRODUCT: Add New Product  ->  sp_create_product  (now takes
--      initial stock)
--  [READ] PRODUCT: Browse and Search Products  ->  fn_list_products  (search
--      + category filter; no price/stock sorting)
--  [UPDATE] PRODUCT: Update Product Details / Deactivate  ->
--      sp_update_product, sp_set_product_active, sp_set_product_group_active
--  [CREATE] CATEGORY: Create Category  ->  sp_create_category
--  [READ] CATEGORY: View Categories and Their Products  ->
--      fn_list_categories
--  [UPDATE] CATEGORY: Edit Category  ->  sp_update_category
--  [DELETE] CATEGORY: Delete Category  ->  sp_delete_category (archives;
--      no row is removed)
--

-- =====================================================================
--  PREPARE (only matters on an older database; safe to repeat)
-- =====================================================================
ALTER TABLE thefad.category ADD COLUMN IF NOT EXISTS is_active BOOLEAN NOT NULL DEFAULT TRUE;
ALTER TABLE thefad.product_photo ADD COLUMN IF NOT EXISTS removed_at TIMESTAMP;

-- =====================================================================
--  MAIN ROUTINES
-- =====================================================================

-- ---------------------------------------------------------------------
-- sp_create_product   [main]
-- Creates a product and all its size/colour variants in one go. Returns the
-- ID of the first variant created.
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS thefad.sp_create_product(character varying, numeric, integer, text, text, text, text[], bytea[], integer);
CREATE OR REPLACE PROCEDURE thefad.sp_create_product(
    IN p_product_name character varying,
    IN p_base_price numeric,
    IN p_category_id integer,
    IN p_description text,
    IN p_sizes text,
    IN p_colors text,
    IN p_image_mimes text[],
    IN p_image_datas bytea[],
    IN p_initial_stock integer,
    IN p_user_id integer,
    INOUT p_product_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_name   VARCHAR := trim(p_product_name);
    v_sizes  TEXT[];
    v_colors TEXT[];
    v_size   TEXT;
    v_color  TEXT;
    v_images INT[] := ARRAY[]::INT[];
    v_img    INT;
    v_i      INT;
    v_new    INT;
    v_count  INT := COALESCE(cardinality(p_image_datas), 0);
    v_stock  INT := COALESCE(p_initial_stock, 0);
BEGIN
    IF v_name IS NULL OR length(v_name) = 0 THEN
        RAISE EXCEPTION 'Product name is required.';
    END IF;
    IF p_base_price IS NULL OR p_base_price <= 0 THEN
        RAISE EXCEPTION 'Price must be greater than zero.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM thefad.category WHERE category_id = p_category_id) THEN
        RAISE EXCEPTION 'Choose a valid category.';
    END IF;
    IF length(COALESCE(p_description, '')) > 1000 THEN
        RAISE EXCEPTION 'Description is too long (1000 characters at most).';
    END IF;
    IF v_count > 8 THEN
        RAISE EXCEPTION 'A product can have up to 8 photos.';
    END IF;
    IF v_count <> COALESCE(cardinality(p_image_mimes), 0) THEN
        RAISE EXCEPTION 'The photo upload was incomplete. Try again.';
    END IF;
    IF v_stock < 0 THEN
        RAISE EXCEPTION 'Initial stock cannot be negative.';
    END IF;
    IF v_stock > 0 AND NOT EXISTS (SELECT 1 FROM thefad.users WHERE user_id = p_user_id AND is_active) THEN
        RAISE EXCEPTION 'A valid staff member is needed to record the initial stock.';
    END IF;

    SELECT COALESCE(array_agg(q.c ORDER BY q.n), ARRAY[NULL]::TEXT[]) INTO v_sizes
      FROM (SELECT upper(trim(u.x)) AS c, MIN(u.n) AS n
              FROM unnest(string_to_array(COALESCE(p_sizes, ''), ',')) WITH ORDINALITY AS u(x, n)
             WHERE trim(u.x) <> '' GROUP BY upper(trim(u.x))) q;
    SELECT COALESCE(array_agg(q.c ORDER BY q.n), ARRAY[NULL]::TEXT[]) INTO v_colors
      FROM (SELECT initcap(trim(u.x)) AS c, MIN(u.n) AS n
              FROM unnest(string_to_array(COALESCE(p_colors, ''), ',')) WITH ORDINALITY AS u(x, n)
             WHERE trim(u.x) <> '' GROUP BY initcap(trim(u.x))) q;

    IF cardinality(v_sizes) * cardinality(v_colors) > 60 THEN
        RAISE EXCEPTION 'That is too many variants at once (60 at most). Add fewer sizes or colors.';
    END IF;

    FOR v_i IN 1..v_count LOOP
        IF p_image_mimes[v_i] NOT IN ('image/jpeg', 'image/png', 'image/webp') THEN
            RAISE EXCEPTION 'Photos must be JPG, PNG or WebP images.';
        END IF;
        IF octet_length(p_image_datas[v_i]) > 3145728 THEN
            RAISE EXCEPTION 'Each photo must be 3 MB or smaller.';
        END IF;
        INSERT INTO thefad.product_image (mime_type, image_data) VALUES (p_image_mimes[v_i], p_image_datas[v_i])
        RETURNING image_id INTO v_img;
        v_images := v_images || v_img;
    END LOOP;

    FOREACH v_color IN ARRAY v_colors LOOP
        FOREACH v_size IN ARRAY v_sizes LOOP
            IF length(COALESCE(v_size, '')) > 20 THEN
                RAISE EXCEPTION 'A size can be at most 20 characters (got "%").', v_size;
            END IF;
            IF length(COALESCE(v_color, '')) > 30 THEN
                RAISE EXCEPTION 'A color can be at most 30 characters (got "%").', v_color;
            END IF;
            IF EXISTS (SELECT 1 FROM thefad.product x
                        WHERE lower(x.product_name) = lower(v_name)
                          AND COALESCE(x.color, '') = COALESCE(v_color, '')
                          AND COALESCE(x.size, '') = COALESCE(v_size, '')) THEN
                RAISE EXCEPTION '% already exists.',
                    v_name || COALESCE(' - ' || v_color, '') || COALESCE(' (' || v_size || ')', '');
            END IF;
            INSERT INTO thefad.product (product_name, color, size, description, base_price, current_price,
                                        current_stock, category_id)
            VALUES (v_name, v_color, v_size, NULLIF(trim(p_description), ''), round(p_base_price, 2),
                    round(p_base_price, 2), 0, p_category_id)
            RETURNING product_id INTO v_new;
            FOR v_i IN 1..v_count LOOP
                INSERT INTO thefad.product_photo (product_id, image_id, sort_order) VALUES (v_new, v_images[v_i], v_i);
            END LOOP;
            IF v_stock > 0 THEN
                PERFORM thefad.fn_apply_stock_change(v_new, p_user_id, 'IN', v_stock);
            END IF;
            IF p_product_id IS NULL THEN
                p_product_id := v_new;
            END IF;
        END LOOP;
    END LOOP;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_list_products   [main]
-- The main product search used by the catalogue screen. Each row is one
-- variant (a size/colour combination) with its cover photo, price, stock
-- and category.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_list_products(
    p_search text DEFAULT NULL::text,
    p_category_id integer DEFAULT NULL::integer,
    p_include_inactive boolean DEFAULT false
) RETURNS TABLE(
    product_id integer,
    product_name character varying,
    color character varying,
    size character varying,
    display_name character varying,
    description text,
    image_id integer,
    base_price numeric,
    current_price numeric,
    current_stock integer,
    category_id integer,
    category_name character varying,
    discount_name character varying,
    discount_percentage integer,
    is_active boolean
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $_$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT p.product_id, p.product_name, p.color, p.size, p.display_name, p.description,
           (SELECT ph.image_id FROM thefad.product_photo ph WHERE ph.product_id = p.product_id
              AND ph.removed_at IS NULL ORDER BY ph.sort_order, ph.image_id LIMIT 1),
           p.base_price,
           CASE WHEN d.discount_id IS NULL THEN p.base_price ELSE p.current_price END,
           p.current_stock, p.category_id, c.category_name, d.discount_name, d.discount_percentage, p.is_active
      FROM thefad.product p
      JOIN thefad.category c ON c.category_id = p.category_id
      LEFT JOIN thefad.discount d
             ON d.discount_id = p.discount_id
            AND CURRENT_DATE BETWEEN d.start_date AND d.end_date
     WHERE (p_include_inactive OR (p.is_active AND c.is_active))
       AND (p_category_id IS NULL OR p.category_id = p_category_id)
       AND (p_search IS NULL
            OR (btrim(p_search) ~ '^[0-9]+$' AND p.product_id = btrim(p_search)::int)
            OR NOT EXISTS (
              SELECT 1 FROM unnest(string_to_array(trim(p_search), ' ')) AS w
               WHERE w <> ''
                 AND NOT (p.display_name ILIKE '%' || w || '%'
                          OR COALESCE(p.description, '') ILIKE '%' || w || '%'
                          OR c.category_name ILIKE '%' || w || '%')))
     ORDER BY c.display_order, c.category_name, p.product_name, p.product_id;
END;
$_$;

-- ---------------------------------------------------------------------
-- sp_update_product   [main]
-- Edits a product. Name, category, price and description can be applied to
-- every variant that shares the old name and category (p_apply_all), while
-- size and colour only change on the selected variant.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_update_product(
    IN p_product_id integer,
    IN p_product_name character varying,
    IN p_base_price numeric,
    IN p_category_id integer,
    IN p_size character varying,
    IN p_color character varying,
    IN p_description text,
    IN p_apply_all boolean
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_name     VARCHAR := trim(p_product_name);
    v_size     VARCHAR := NULLIF(upper(trim(p_size)), '');
    v_color    VARCHAR := NULLIF(initcap(trim(p_color)), '');
    v_old_name VARCHAR;
    v_old_cat  INT;
BEGIN
    IF v_name IS NULL OR length(v_name) = 0 THEN
        RAISE EXCEPTION 'Product name is required.';
    END IF;
    IF p_base_price IS NULL OR p_base_price <= 0 THEN
        RAISE EXCEPTION 'Price must be greater than zero.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM thefad.category WHERE category_id = p_category_id) THEN
        RAISE EXCEPTION 'Choose a valid category.';
    END IF;
    IF length(COALESCE(p_description, '')) > 1000 THEN
        RAISE EXCEPTION 'Description is too long (1000 characters at most).';
    END IF;
    IF length(COALESCE(v_size, '')) > 20 THEN
        RAISE EXCEPTION 'A size can be at most 20 characters.';
    END IF;
    IF length(COALESCE(v_color, '')) > 30 THEN
        RAISE EXCEPTION 'A color can be at most 30 characters.';
    END IF;

    SELECT pr.product_name, pr.category_id INTO v_old_name, v_old_cat
      FROM thefad.product pr WHERE pr.product_id = p_product_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found.';
    END IF;

    IF EXISTS (SELECT 1 FROM thefad.product x
                WHERE x.product_id <> p_product_id AND lower(x.product_name) = lower(v_name)
                  AND COALESCE(x.color, '') = COALESCE(v_color, '')
                  AND COALESCE(x.size, '') = COALESCE(v_size, '')) THEN
        RAISE EXCEPTION '% already exists.',
            v_name || COALESCE(' - ' || v_color, '') || COALESCE(' (' || v_size || ')', '');
    END IF;

    UPDATE thefad.product SET size = v_size, color = v_color WHERE product_id = p_product_id;

    UPDATE thefad.product pr
       SET product_name  = v_name,
           category_id   = p_category_id,
           base_price    = round(p_base_price, 2),
           description   = NULLIF(trim(p_description), ''),
           -- keep the promo price cache in step with any current or upcoming promo
           current_price = COALESCE(
                              GREATEST(0.01, round(p_base_price * (100 - (SELECT d.discount_percentage
                                                                            FROM thefad.discount d
                                                                           WHERE d.discount_id = pr.discount_id
                                                                             AND d.end_date >= CURRENT_DATE)) / 100.0, 2)),
                              round(p_base_price, 2))
     WHERE pr.product_id = p_product_id
        OR (COALESCE(p_apply_all, FALSE) AND pr.product_name = v_old_name AND pr.category_id = v_old_cat);
END;
$$;

-- ---------------------------------------------------------------------
-- sp_set_product_active   [main]
-- Switches one product variant on or off (soft delete). Errors if the
-- product is not found.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_set_product_active(
    IN p_product_id integer,
    IN p_active boolean
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    UPDATE thefad.product SET is_active = p_active WHERE product_id = p_product_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Product not found.'; END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_set_product_group_active   [supporting]
-- Switches every color and size of one product on or off. The group is
-- identified by the product name and category of the given product.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_set_product_group_active(
    IN p_product_id integer,
    IN p_active boolean
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_name VARCHAR;
    v_cat  INT;
BEGIN
    SELECT product_name, category_id INTO v_name, v_cat
      FROM thefad.product WHERE product_id = p_product_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Product not found.'; END IF;
    UPDATE thefad.product SET is_active = p_active
     WHERE product_name = v_name AND category_id = v_cat;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_create_category   [main]
-- Creates a category. The name is required and must be unique (a friendly
-- message is shown on a duplicate), and the display order cannot be
-- negative. Returns the new category ID.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_create_category(
    IN p_category_name character varying,
    IN p_display_order integer,
    INOUT p_category_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    IF p_category_name IS NULL OR length(trim(p_category_name)) = 0 THEN
        RAISE EXCEPTION 'Category name is required.';
    END IF;
    IF COALESCE(p_display_order, 0) < 0 THEN
        RAISE EXCEPTION 'Display order cannot be negative.';
    END IF;
    INSERT INTO thefad.category (category_name, display_order)
    VALUES (trim(p_category_name), COALESCE(p_display_order, 0))
    RETURNING category_id INTO p_category_id;
EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'A category named "%" already exists.', trim(p_category_name);
END;
$$;

-- ---------------------------------------------------------------------
-- fn_list_categories   [main]
-- Lists all categories with the number of products in each, ordered by
-- display order and then name.
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS thefad.fn_list_categories();
CREATE OR REPLACE FUNCTION thefad.fn_list_categories(
    p_include_inactive boolean DEFAULT false
) RETURNS TABLE(
    category_id integer,
    category_name character varying,
    display_order integer,
    product_count bigint,
    is_active boolean
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT c.category_id, c.category_name, c.display_order, COUNT(p.product_id), c.is_active
      FROM thefad.category c
      LEFT JOIN thefad.product p ON p.category_id = c.category_id
     WHERE p_include_inactive OR c.is_active
     GROUP BY c.category_id, c.category_name, c.display_order, c.is_active
     ORDER BY c.display_order, c.category_name;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_update_category   [main]
-- Renames a category and/or changes its display order, with the same
-- validations as sp_create_category.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_update_category(
    IN p_category_id integer,
    IN p_category_name character varying,
    IN p_display_order integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    IF p_category_name IS NULL OR length(trim(p_category_name)) = 0 THEN
        RAISE EXCEPTION 'Category name is required.';
    END IF;
    IF COALESCE(p_display_order, 0) < 0 THEN
        RAISE EXCEPTION 'Display order cannot be negative.';
    END IF;
    UPDATE thefad.category
       SET category_name = trim(p_category_name), display_order = COALESCE(p_display_order, 0)
     WHERE category_id = p_category_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Category not found.'; END IF;
EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'A category named "%" already exists.', trim(p_category_name);
END;
$$;

-- ---------------------------------------------------------------------
-- sp_delete_category   [main]
-- Archives a category (soft delete: sets is_active = false) and switches
-- off every product inside it, so the whole category leaves the shop. The
-- rows are kept and Restore brings the category and its products back.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_delete_category(
    IN p_category_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    PERFORM 1 FROM thefad.category WHERE category_id = p_category_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Category not found.'; END IF;
    UPDATE thefad.product SET is_active = false WHERE category_id = p_category_id AND is_active;
    UPDATE thefad.category SET is_active = false WHERE category_id = p_category_id;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_set_category_active   [supporting]
-- Restores or archives a category without deleting the row. It mirrors the
-- category's state onto its products, so restoring returns them to the shop.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_set_category_active(
    IN p_category_id integer,
    IN p_active boolean
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    PERFORM 1 FROM thefad.category WHERE category_id = p_category_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Category not found.'; END IF;
    UPDATE thefad.product SET is_active = COALESCE(p_active, false)
     WHERE category_id = p_category_id
       AND is_active IS DISTINCT FROM COALESCE(p_active, false);
    UPDATE thefad.category SET is_active = COALESCE(p_active, false) WHERE category_id = p_category_id;
END;
$$;

-- =====================================================================
--  SUPPORTING ROUTINES (used by the main ones or by the app)
-- =====================================================================

-- ---------------------------------------------------------------------
-- sp_add_variant   [supporting]
-- Clones a product into a new size and/or colour. Returns the new product
-- ID.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_add_variant(
    IN p_product_id integer,
    IN p_size character varying,
    IN p_color character varying,
    INOUT p_new_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_p     thefad.product%ROWTYPE;
    v_size  VARCHAR;
    v_color VARCHAR;
BEGIN
    SELECT * INTO v_p FROM thefad.product WHERE product_id = p_product_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found.';
    END IF;
    v_size  := COALESCE(NULLIF(upper(trim(p_size)), ''), v_p.size);
    v_color := COALESCE(NULLIF(initcap(trim(p_color)), ''), v_p.color);
    IF v_size IS NOT DISTINCT FROM v_p.size AND v_color IS NOT DISTINCT FROM v_p.color THEN
        RAISE EXCEPTION 'Enter a new size or a new color.';
    END IF;
    IF length(COALESCE(v_size, '')) > 20 THEN
        RAISE EXCEPTION 'A size can be at most 20 characters.';
    END IF;
    IF length(COALESCE(v_color, '')) > 30 THEN
        RAISE EXCEPTION 'A color can be at most 30 characters.';
    END IF;
    IF EXISTS (SELECT 1 FROM thefad.product x
                WHERE lower(x.product_name) = lower(v_p.product_name)
                  AND COALESCE(x.color, '') = COALESCE(v_color, '')
                  AND COALESCE(x.size, '') = COALESCE(v_size, '')) THEN
        RAISE EXCEPTION '% already exists.',
            v_p.product_name || COALESCE(' - ' || v_color, '') || COALESCE(' (' || v_size || ')', '');
    END IF;

    INSERT INTO thefad.product (product_name, color, size, description, base_price, current_price,
                                current_stock, category_id, discount_id, is_active)
    VALUES (v_p.product_name, v_color, v_size, v_p.description, v_p.base_price, v_p.current_price,
            0, v_p.category_id, v_p.discount_id, v_p.is_active)
    RETURNING product_id INTO p_new_id;

    IF v_color IS NOT DISTINCT FROM v_p.color THEN
        INSERT INTO thefad.product_photo (product_id, image_id, sort_order)
        SELECT p_new_id, ph.image_id, ph.sort_order FROM thefad.product_photo ph
         WHERE ph.product_id = p_product_id AND ph.removed_at IS NULL;
    END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_get_product   [supporting]
-- Returns one product variant by ID, including its cover photo (the photo
-- with the lowest sort order).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_get_product(
    p_product_id integer
) RETURNS TABLE(
    product_id integer,
    product_name character varying,
    color character varying,
    size character varying,
    description text,
    image_id integer,
    base_price numeric,
    category_id integer,
    current_stock integer,
    is_active boolean
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT p.product_id, p.product_name, p.color, p.size, p.description,
           (SELECT ph.image_id FROM thefad.product_photo ph WHERE ph.product_id = p.product_id
              AND ph.removed_at IS NULL ORDER BY ph.sort_order, ph.image_id LIMIT 1),
           p.base_price, p.category_id, p.current_stock, p.is_active
      FROM thefad.product p WHERE p.product_id = p_product_id;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_list_variants   [supporting]
-- Lists every variant of a product, meaning all rows that share its name
-- and category. Shows each variant's colour, size, price, stock, active
-- flag and cover photo. Current price comes from fn_effective_price.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_list_variants(
    p_product_id integer
) RETURNS TABLE(
    product_id integer,
    color character varying,
    size character varying,
    base_price numeric,
    current_price numeric,
    current_stock integer,
    is_active boolean,
    image_id integer
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT s.product_id, s.color, s.size, s.base_price, thefad.fn_effective_price(s.product_id),
           s.current_stock, s.is_active,
           (SELECT ph.image_id FROM thefad.product_photo ph WHERE ph.product_id = s.product_id
              AND ph.removed_at IS NULL ORDER BY ph.sort_order, ph.image_id LIMIT 1)
      FROM thefad.product p
      JOIN thefad.product s ON s.product_name = p.product_name AND s.category_id = p.category_id
     WHERE p.product_id = p_product_id
     ORDER BY s.product_id;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_effective_price   [supporting]
-- The single source of truth for what a product costs right now. If a promo
-- is linked and today is inside its date range, returns the base price
-- reduced by the promo percentage (rounded to 2 decimals, never below
-- 0.01). Otherwise returns the base price. sp_create_sale and
-- fn_list_variants use it.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_effective_price(
    p_product_id integer
) RETURNS numeric
    LANGUAGE sql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
    SELECT CASE WHEN d.discount_id IS NULL THEN p.base_price
                ELSE GREATEST(0.01, ROUND(p.base_price * (100 - d.discount_percentage) / 100.0, 2)) END
      FROM thefad.product p
      LEFT JOIN thefad.discount d
             ON d.discount_id = p.discount_id
            AND CURRENT_DATE BETWEEN d.start_date AND d.end_date
     WHERE p.product_id = p_product_id;
$$;

-- ---------------------------------------------------------------------
-- sp_add_product_photo   [supporting]
-- Adds a photo to a product, or to every variant with the same name,
-- category and colour when p_apply_all is true. Returns the image ID.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_add_product_photo(
    IN p_product_id integer,
    IN p_mime character varying,
    IN p_data bytea,
    IN p_apply_all boolean,
    INOUT p_image_id integer
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_name  VARCHAR;
    v_cat   INT;
    v_color VARCHAR;
BEGIN
    IF p_data IS NULL OR p_mime NOT IN ('image/jpeg', 'image/png', 'image/webp') THEN
        RAISE EXCEPTION 'The photo must be a JPG, PNG or WebP image.';
    END IF;
    IF octet_length(p_data) > 3145728 THEN
        RAISE EXCEPTION 'Each photo must be 3 MB or smaller.';
    END IF;
    SELECT pr.product_name, pr.category_id, pr.color INTO v_name, v_cat, v_color
      FROM thefad.product pr WHERE pr.product_id = p_product_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found.';
    END IF;
    IF EXISTS (SELECT 1 FROM thefad.product t
                WHERE (t.product_id = p_product_id
                       OR (COALESCE(p_apply_all, FALSE) AND t.product_name = v_name AND t.category_id = v_cat
                           AND COALESCE(t.color, '') = COALESCE(v_color, '')))
                  AND (SELECT COUNT(*) FROM thefad.product_photo ph
                        WHERE ph.product_id = t.product_id AND ph.removed_at IS NULL) >= 8) THEN
        RAISE EXCEPTION 'A product can have up to 8 photos. Remove one first.';
    END IF;

    INSERT INTO thefad.product_image (mime_type, image_data) VALUES (p_mime, p_data)
    RETURNING image_id INTO p_image_id;

    INSERT INTO thefad.product_photo (product_id, image_id, sort_order)
    SELECT t.product_id, p_image_id,
           COALESCE((SELECT MAX(ph.sort_order) FROM thefad.product_photo ph
                      WHERE ph.product_id = t.product_id AND ph.removed_at IS NULL), 0) + 1
      FROM thefad.product t
     WHERE t.product_id = p_product_id
        OR (COALESCE(p_apply_all, FALSE) AND t.product_name = v_name AND t.category_id = v_cat
            AND COALESCE(t.color, '') = COALESCE(v_color, ''));
END;
$$;

-- ---------------------------------------------------------------------
-- sp_remove_product_photo   [supporting]
-- Unlinks a photo from a product (or from all matching variants) by
-- stamping removed_at. The link row and the stored image bytes are kept.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_remove_product_photo(
    IN p_product_id integer,
    IN p_image_id integer,
    IN p_apply_all boolean
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_name  VARCHAR;
    v_cat   INT;
    v_color VARCHAR;
    v_rows  INT;
BEGIN
    SELECT pr.product_name, pr.category_id, pr.color INTO v_name, v_cat, v_color
      FROM thefad.product pr WHERE pr.product_id = p_product_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found.';
    END IF;
    UPDATE thefad.product_photo ph
       SET removed_at = LOCALTIMESTAMP
      FROM thefad.product t
     WHERE ph.image_id = p_image_id AND ph.product_id = t.product_id
       AND ph.removed_at IS NULL
       AND (t.product_id = p_product_id
            OR (COALESCE(p_apply_all, FALSE) AND t.product_name = v_name AND t.category_id = v_cat
                AND COALESCE(t.color, '') = COALESCE(v_color, '')));
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows = 0 THEN
        RAISE EXCEPTION 'That photo is not on this product.';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- sp_set_cover_photo   [supporting]
-- Makes a photo the cover (first) photo by giving it a sort order lower
-- than the current lowest. Can apply to all variants of the same colour.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_set_cover_photo(
    IN p_product_id integer,
    IN p_image_id integer,
    IN p_apply_all boolean
)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_name  VARCHAR;
    v_cat   INT;
    v_color VARCHAR;
    v_rows  INT;
BEGIN
    SELECT pr.product_name, pr.category_id, pr.color INTO v_name, v_cat, v_color
      FROM thefad.product pr WHERE pr.product_id = p_product_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found.';
    END IF;
    UPDATE thefad.product_photo ph
       SET sort_order = COALESCE((SELECT MIN(x.sort_order) FROM thefad.product_photo x
                                   WHERE x.product_id = ph.product_id AND x.removed_at IS NULL), 0) - 1
      FROM thefad.product t
     WHERE ph.image_id = p_image_id AND ph.product_id = t.product_id AND ph.removed_at IS NULL
       AND (t.product_id = p_product_id
            OR (COALESCE(p_apply_all, FALSE) AND t.product_name = v_name AND t.category_id = v_cat
                AND COALESCE(t.color, '') = COALESCE(v_color, '')));
    GET DIAGNOSTICS v_rows = ROW_COUNT;
    IF v_rows = 0 THEN
        RAISE EXCEPTION 'That photo is not on this product.';
    END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_list_product_photos   [supporting]
-- Returns the photo IDs of one product in display order.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_list_product_photos(
    p_product_id integer
) RETURNS TABLE(
    image_id integer,
    sort_order integer
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT ph.image_id, ph.sort_order FROM thefad.product_photo ph
     WHERE ph.product_id = p_product_id AND ph.removed_at IS NULL
     ORDER BY ph.sort_order, ph.image_id;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_get_image   [supporting]
-- Returns the MIME type and the raw image bytes for one image ID, so the
-- app can serve the picture.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_get_image(
    p_image_id integer
) RETURNS TABLE(
    mime_type character varying,
    image_data bytea
)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY SELECT i.mime_type, i.image_data FROM thefad.product_image i WHERE i.image_id = p_image_id;
END;
$$;
