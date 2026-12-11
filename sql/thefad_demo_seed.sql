-- =====================================================================
--  THE FAD DATABASE  -  DEMO POPULATION SEED
--
--  Run AFTER sql/thefad_setup.sql on an EMPTY database, once.
--  Runs inside a single transaction; if anything fails, nothing is saved.
--  Then run `npm run seed:photos` to attach the sample product images.
--
--  DEMO LOGINS (testing/demo only):
--      admin      /  Admin@12345      (Management PIN: 123456)
--      cashier1   /  Cashier@12345
--      cashier2   /  Cashier@12345
--      cashier3   /  Cashier@12345
-- =====================================================================

BEGIN;

-- Guard: only seed an empty database ------------------------------------
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM thefad.users)
       OR EXISTS (SELECT 1 FROM thefad.product)
       OR EXISTS (SELECT 1 FROM thefad.category) THEN
        RAISE EXCEPTION 'This database already has data. Run this seed on an empty database (after sql/thefad_setup.sql).';
    END IF;
END $$;

-- ---------------------------------------------------------------------
-- STEP 1: Store shift settings, staff accounts, and admin PIN
-- ---------------------------------------------------------------------
SELECT set_config('app.current_user', '', false);

DO $$
DECLARE
    x       INT;
    v_admin INT;
BEGIN
    CALL thefad.sp_save_shift_setting('09:00', '17:00', 15, '1,2,3,4,5,6');

    CALL thefad.sp_create_staff('admin',    'Admin@12345',   'Maria', NULL, 'Santos', 'AD', 'admin@thefad.example', NULL,            CURRENT_DATE - 300, x);
    CALL thefad.sp_create_staff('cashier1', 'Cashier@12345', 'Juan',  NULL, 'Dela Cruz', 'CA', 'juan@thefad.example',  'Counter 1',     CURRENT_DATE - 200, x);
    CALL thefad.sp_create_staff('cashier2', 'Cashier@12345', 'Ana',   NULL, 'Reyes',     'CA', 'ana@thefad.example',   'Counter 2',     CURRENT_DATE - 150, x);
    CALL thefad.sp_create_staff('cashier3', 'Cashier@12345', 'Paolo', NULL, 'Lim',       'CA', 'paolo@thefad.example', 'Online Orders', CURRENT_DATE - 90,  x);
    CALL thefad.sp_create_staff('former',   'Cashier@12345', 'Carlo', NULL, 'Mendoza',   'CA', 'carlo@thefad.example', 'Counter 1',     CURRENT_DATE - 400, x);
    CALL thefad.sp_set_staff_active(x, FALSE);

    SELECT user_id INTO v_admin FROM thefad.users WHERE username = 'admin';
    CALL thefad.sp_set_management_pin(v_admin, 'Admin@12345', '123456');
END $$;

-- ---------------------------------------------------------------------
-- STEP 2: Categories
-- ---------------------------------------------------------------------
SELECT set_config('app.current_user', 'admin', false);

DO $$
DECLARE
    x INT;
BEGIN
    CALL thefad.sp_create_category('Tops',        1, x);
    CALL thefad.sp_create_category('Bottoms',     2, x);
    CALL thefad.sp_create_category('Dresses',     3, x);
    CALL thefad.sp_create_category('Outerwear',   4, x);
    CALL thefad.sp_create_category('Accessories', 5, x);
END $$;

-- ---------------------------------------------------------------------
-- STEP 3: Products (each size x color becomes one variant) + opening stock
-- ---------------------------------------------------------------------
DO $$
DECLARE
    r        RECORD;
    v_admin  INT := (SELECT user_id FROM thefad.users WHERE username = 'admin');
    v_cat    INT;
    x        INT;
BEGIN
    FOR r IN
        SELECT * FROM (VALUES
            ('Classic Cotton Tee',    299, 'Tops',        'Soft everyday cotton tee.',               'S,M,L,XL',     'Black,White',  20),
            ('Oversized Graphic Tee', 399, 'Tops',        'Relaxed fit tee with a printed graphic.', 'S,M,L',        'White,Sage',   15),
            ('Polo Shirt',            449, 'Tops',        'Breathable pique polo.',                  'M,L,XL',       'Navy,Maroon',  12),
            ('Slim Fit Jeans',        899, 'Bottoms',     'Stretch denim, slim fit.',                '28,30,32,34',  'Blue,Black',   10),
            ('Cargo Shorts',          549, 'Bottoms',     'Cotton cargo shorts with side pockets.',  'S,M,L',        'Khaki,Black',  14),
            ('Jogger Pants',          649, 'Bottoms',     'Fleece joggers with elastic cuffs.',      'S,M,L',        'Gray',          4),
            ('Floral Midi Dress',    1099, 'Dresses',     'Lightweight floral midi dress.',          'S,M,L',        'Floral',        8),
            ('Satin Slip Dress',     1299, 'Dresses',     'Satin slip dress with adjustable straps.','S,M',          'Black,Wine',    6),
            ('Denim Jacket',         1499, 'Outerwear',   'Classic denim jacket.',                   'M,L',          'Blue',          7),
            ('Pullover Hoodie',       999, 'Outerwear',   'Heavyweight pullover hoodie.',            'S,M,L,XL',     'Gray,Black',   12),
            ('Bucket Hat',            249, 'Accessories', 'Cotton bucket hat.',                      'FREE',         'Black,Beige',  25),
            ('Canvas Tote Bag',       349, 'Accessories', 'Everyday canvas tote.',                   'FREE',         'Natural',      18)
        ) AS t(name, price, cat, descr, sizes, colours, stock)
    LOOP
        SELECT category_id INTO v_cat FROM thefad.category WHERE category_name = r.cat;
        CALL thefad.sp_create_product(r.name, r.price, v_cat, r.descr, r.sizes, r.colours,
                                      ARRAY[]::text[], ARRAY[]::bytea[], r.stock, v_admin, x);
    END LOOP;

    UPDATE thefad.inventory_logs SET logged_at = (CURRENT_DATE - 8) + TIME '08:00';
END $$;

-- ---------------------------------------------------------------------
-- STEP 4: Upcoming & Ended Promos (active promo created in timeline)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    x INT;
BEGIN
    CALL thefad.sp_create_discount('Year-End Store Sale',  10, CURRENT_DATE + 14, CURRENT_DATE + 21, 'NONE', NULL, NULL, x);
    CALL thefad.sp_create_discount('Back-to-School Sale',  15, CURRENT_DATE - 40, CURRENT_DATE - 30, 'NONE', NULL, NULL, x);
END $$;

-- ---------------------------------------------------------------------
-- STEP 5: Last 7 days of sales, stock moves, refunds, and active promo
-- ---------------------------------------------------------------------
DO $seed$
DECLARE
    ev       JSONB := $json$[
      {"id":1,  "d":7,"t":"10:15","k":"sale","who":"cashier1","type":"Walk-in","pay":"Cash",
        "cart":[["Classic Cotton Tee - Black (M)",2],["Bucket Hat - Black (FREE)",1]]},
      {"id":2,  "d":7,"t":"13:40","k":"sale","who":"cashier2","type":"Walk-in","pay":"GCash",
        "cart":[["Slim Fit Jeans - Blue (32)",1]]},
      {"id":3,  "d":7,"t":"15:05","k":"sale","who":"cashier1","type":"Walk-in","pay":"Cash",
        "cart":[["Denim Jacket - Blue (M)",1]]},

      {"id":4,  "d":6,"t":"09:50","k":"sale","who":"cashier2","type":"Walk-in","pay":"Cash",
        "cart":[["Polo Shirt - Navy (L)",1],["Cargo Shorts - Khaki (M)",1]]},
      {"id":5,  "d":6,"t":"12:20","k":"sale","who":"cashier3","type":"Delivery","pay":"GCash",
        "cust":"Liza Fernandez","tel":"0917 100 0001","addr":"Blk 4 Lot 7, Mabolo, Cebu City",
        "cart":[["Floral Midi Dress - Floral (M)",1],["Canvas Tote Bag - Natural (FREE)",1]],
        "then":["Out_for_Delivery","Completed"],"rider":["Lalamove","0917 900 0001"]},
      {"id":6,  "d":6,"t":"16:10","k":"sale","who":"cashier2","type":"Walk-in","pay":"Cash",
        "cart":[["Classic Cotton Tee - White (L)",3]]},

      {"id":7,  "d":5,"t":"08:30","k":"in","who":"admin","item":"Classic Cotton Tee - Black (M)","qty":15},
      {"id":8,  "d":5,"t":"11:00","k":"sale","who":"cashier1","type":"Walk-in","pay":"GCash",
        "cart":[["Jogger Pants - Gray (M)",2]]},
      {"id":9,  "d":5,"t":"14:25","k":"sale","who":"cashier3","type":"Delivery","pay":"Cash",
        "cust":"Ramon Villanueva","tel":"0917 100 0002","addr":"Guadalupe, Cebu City",
        "cart":[["Slim Fit Jeans - Black (30)",1],["Classic Cotton Tee - Black (M)",1]],
        "then":["Cancelled"]},

      {"id":10, "d":4,"t":"10:05","k":"sale","who":"cashier1","type":"Walk-in","pay":"Cash",
        "cart":[["Satin Slip Dress - Black (S)",1]]},
      {"id":11, "d":4,"t":"13:30","k":"sale","who":"cashier2","type":"Walk-in","pay":"Cash",
        "cart":[["Oversized Graphic Tee - White (M)",2],["Bucket Hat - Beige (FREE)",1]]},
      {"id":12, "d":4,"t":"15:00","k":"refund","who":"admin","ref":11,
        "item":"Oversized Graphic Tee - White (M)","qty":1,"pay":"Cash","reason":"Wrong size"},
      {"id":13, "d":4,"t":"16:30","k":"out","who":"admin","item":"Satin Slip Dress - Wine (M)","qty":1},

      {"id":14, "d":3,"t":"09:40","k":"sale","who":"cashier1","type":"Walk-in","pay":"Cash",
        "cart":[["Polo Shirt - Maroon (M)",2]]},
      {"id":15, "d":3,"t":"11:55","k":"sale","who":"cashier3","type":"Delivery","pay":"GCash",
        "cust":"Grace Tan","tel":"0917 100 0003","addr":"Lahug, Cebu City",
        "cart":[["Cargo Shorts - Black (M)",1],["Classic Cotton Tee - White (S)",2]],
        "then":["Out_for_Delivery","Completed"],"rider":["Grab Express","0918 900 0002"]},
      {"id":16, "d":3,"t":"15:45","k":"sale","who":"cashier1","type":"Walk-in","pay":"GCash",
        "cart":[["Pullover Hoodie - Black (M)",1]]},
      {"id":17, "d":3,"t":"17:00","k":"adjust","who":"admin","item":"Jogger Pants - Gray (M)","count":1},

      {"id":18, "d":2,"t":"08:30","k":"promo","who":"admin","name":"Holiday Hoodie Sale","pct":20,
        "start":-2,"end":12,"item":"Pullover Hoodie - Gray (M)"},
      {"id":19, "d":2,"t":"10:20","k":"sale","who":"cashier2","type":"Walk-in","pay":"Cash",
        "cart":[["Pullover Hoodie - Gray (L)",1],["Bucket Hat - Black (FREE)",1]]},
      {"id":20, "d":2,"t":"13:10","k":"sale","who":"cashier1","type":"Walk-in","pay":"GCash",
        "cart":[["Pullover Hoodie - Black (L)",2],["Slim Fit Jeans - Blue (30)",1]]},
      {"id":21, "d":2,"t":"16:00","k":"sale","who":"cashier3","type":"Delivery","pay":"Cash",
        "cust":"Joel Navarro","tel":"0917 100 0004","addr":"Poblacion, Talisay City, Cebu",
        "cart":[["Pullover Hoodie - Gray (S)",1],["Classic Cotton Tee - Black (L)",1]],
        "then":["Out_for_Delivery","Completed"],"rider":["Lalamove","0917 900 0003"]},

      {"id":22, "d":1,"t":"08:20","k":"in","who":"admin","item":"Jogger Pants - Gray (S)","qty":12},
      {"id":23, "d":1,"t":"10:30","k":"sale","who":"cashier1","type":"Walk-in","pay":"Cash",
        "cart":[["Classic Cotton Tee - Black (L)",2],["Canvas Tote Bag - Natural (FREE)",1]]},
      {"id":24, "d":1,"t":"12:45","k":"sale","who":"cashier2","type":"Walk-in","pay":"GCash",
        "cart":[["Denim Jacket - Blue (L)",1],["Polo Shirt - Navy (XL)",1]]},
      {"id":25, "d":1,"t":"15:30","k":"sale","who":"cashier3","type":"Delivery","pay":"GCash",
        "cust":"Katrina Uy","tel":"0917 100 0005","addr":"Banilad, Cebu City",
        "cart":[["Floral Midi Dress - Floral (S)",1],["Satin Slip Dress - Black (M)",1]],
        "then":["Out_for_Delivery","Completed"],"rider":["Grab Express","0918 900 0004"]},
      {"id":26, "d":1,"t":"17:00","k":"refund","who":"admin","ref":25,
        "item":"Floral Midi Dress - Floral (S)","qty":1,"pay":"GCash","reason":"Did not fit"},

      {"id":27, "d":0,"t":"09:10","k":"sale","who":"cashier2","type":"Walk-in","pay":"Cash",
        "cart":[["Classic Cotton Tee - White (M)",2],["Bucket Hat - Beige (FREE)",1]]},
      {"id":28, "d":0,"t":"10:00","k":"sale","who":"cashier1","type":"Walk-in","pay":"GCash",
        "cart":[["Pullover Hoodie - Gray (M)",1]]},
      {"id":29, "d":0,"t":"10:40","k":"sale","who":"cashier3","type":"Delivery","pay":"GCash",
        "cust":"Nina Castillo","tel":"0917 100 0006","addr":"Subangdaku, Mandaue City, Cebu",
        "cart":[["Slim Fit Jeans - Black (32)",1],["Classic Cotton Tee - Black (M)",1]]},
      {"id":30, "d":0,"t":"11:15","k":"sale","who":"cashier3","type":"Delivery","pay":"Cash",
        "cust":"Ben Ocampo","tel":"0917 100 0007","addr":"Basak, Lapu-Lapu City, Cebu",
        "cart":[["Cargo Shorts - Khaki (L)",2]],
        "then":["Out_for_Delivery"],"rider":["Lalamove","0917 900 0005"]}
    ]$json$;
    e        JSONB;
    v_ts     TIMESTAMP;
    v_user   INT;
    v_maxlog BIGINT;
    v_sale   INT;
    v_ref    INT;
    v_item   INT;
    v_bal    INT;
    v_new    INT;
    v_pid    INT;
    v_items  JSONB;
    v_ids    JSONB := '{}'::jsonb;
    c        JSONB;
    st       TEXT;
BEGIN
    FOR e IN SELECT value FROM jsonb_array_elements(ev) LOOP
        SELECT user_id INTO v_user FROM thefad.users WHERE username = e->>'who';
        PERFORM set_config('app.current_user', e->>'who', false);
        v_ts := LEAST((CURRENT_DATE - (e->>'d')::int) + (e->>'t')::time, LOCALTIMESTAMP(0));
        SELECT COALESCE(max(log_id), 0) INTO v_maxlog FROM thefad.inventory_logs;

        IF e ? 'item' THEN
            SELECT product_id INTO v_pid FROM thefad.product WHERE display_name = e->>'item';
            IF v_pid IS NULL THEN RAISE EXCEPTION 'Seed: product "%" not found', e->>'item'; END IF;
        END IF;

        CASE e->>'k'
        WHEN 'sale' THEN
            v_items := '[]'::jsonb;
            FOR c IN SELECT value FROM jsonb_array_elements(e->'cart') LOOP
                SELECT product_id INTO v_pid FROM thefad.product WHERE display_name = c->>0;
                IF v_pid IS NULL THEN RAISE EXCEPTION 'Seed: product "%" not found', c->>0; END IF;
                v_items := v_items || jsonb_build_object('product_id', v_pid, 'quantity', (c->>1)::int);
            END LOOP;
            CALL thefad.sp_create_sale(v_user, e->>'type', e->>'pay', e->>'cust', e->>'tel', e->>'addr', v_items, v_sale);
            IF e ? 'then' THEN
                FOR st IN SELECT jsonb_array_elements_text(e->'then') LOOP
                    CALL thefad.sp_update_order_status(v_user, v_sale, st,
                         CASE WHEN st = 'Out_for_Delivery' THEN e #>> '{rider,0}' END,
                         CASE WHEN st = 'Out_for_Delivery' THEN e #>> '{rider,1}' END);
                END LOOP;
            END IF;
            UPDATE thefad.sales SET sale_date = v_ts WHERE sale_id = v_sale;
            v_ids := v_ids || jsonb_build_object(e->>'id', v_sale);

        WHEN 'in'     THEN CALL thefad.sp_stock_in(v_user, v_pid, (e->>'qty')::int, v_bal);
        WHEN 'out'    THEN CALL thefad.sp_stock_out(v_user, v_pid, (e->>'qty')::int, v_bal);
        WHEN 'adjust' THEN CALL thefad.sp_adjust_stock(v_user, v_pid, (e->>'count')::int, v_bal);

        WHEN 'refund' THEN
            v_sale := (v_ids ->> (e->>'ref'))::int;
            SELECT item_id INTO v_item FROM thefad.sale_item WHERE sale_id = v_sale AND product_id = v_pid;
            CALL thefad.sp_process_refund(v_user, v_sale, v_item, (e->>'qty')::int, e->>'reason', e->>'pay', v_ref);
            UPDATE thefad.refund SET refund_date = v_ts WHERE refund_id = v_ref;

        WHEN 'promo' THEN
            CALL thefad.sp_create_discount(e->>'name', (e->>'pct')::int,
                 CURRENT_DATE + (e->>'start')::int, CURRENT_DATE + (e->>'end')::int, 'PRODUCT', v_pid, NULL, v_new);

        ELSE RAISE EXCEPTION 'Seed: unknown event kind %', e->>'k';
        END CASE;

        UPDATE thefad.inventory_logs SET logged_at = v_ts WHERE log_id > v_maxlog;
    END LOOP;
END $seed$;

-- ---------------------------------------------------------------------
-- STEP 6: A week of attendance (Mon-Sat)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    u    RECORD;
    d    INT;
    tin  TIMESTAMP;
    tout TIMESTAMP;
    x    INT;
BEGIN
    PERFORM set_config('app.current_user', 'admin', false);
    FOR u IN SELECT user_id FROM thefad.users WHERE is_active ORDER BY user_id LOOP
        FOR d IN 1..8 LOOP
            CONTINUE WHEN extract(dow FROM CURRENT_DATE - d) = 0;
            tin  := (CURRENT_DATE - d) + TIME '09:00' + make_interval(mins => ((u.user_id * 11 + d * 13) % 30) - 10);
            tout := (CURRENT_DATE - d) + TIME '17:00' + make_interval(mins => (u.user_id + d) % 20);
            CALL thefad.sp_save_shift(NULL, u.user_id, tin, tout, 'Seed data', TIME '09:00', 15, 8, 12, x);
        END LOOP;
    END LOOP;
END $$;

-- ---------------------------------------------------------------------
-- STEP 7: Upcoming overtime permit (next Sunday, cashier1)
-- ---------------------------------------------------------------------
DO $$
DECLARE
    x       INT;
    v_admin INT;
    v_cash  INT;
    v_sun   DATE := CURRENT_DATE + ((7 - extract(dow FROM CURRENT_DATE)::int) % 7)
                    + CASE WHEN extract(dow FROM CURRENT_DATE) = 0 THEN 7 ELSE 0 END;
BEGIN
    PERFORM set_config('app.current_user', 'admin', false);
    SELECT user_id INTO v_admin FROM thefad.users WHERE username = 'admin';
    SELECT user_id INTO v_cash  FROM thefad.users WHERE username = 'cashier1';
    CALL thefad.sp_allow_overtime(v_admin, v_cash, v_sun, TIME '08:00', TIME '11:00', 15, 'Inventory count', x);
END $$;

COMMIT;

SELECT set_config('app.current_user', '', false);

SELECT 'staff (active / total)'            AS what, count(*) FILTER (WHERE is_active) || ' / ' || count(*) AS loaded FROM thefad.users
UNION ALL SELECT 'categories',               count(*)::text FROM thefad.category
UNION ALL SELECT 'product variants',         count(*)::text FROM thefad.product
UNION ALL SELECT 'promos',                   count(*)::text FROM thefad.discount
UNION ALL SELECT 'sales',                    count(*)::text FROM thefad.sales
UNION ALL SELECT 'refunds',                  count(*)::text FROM thefad.refund
UNION ALL SELECT 'stock log entries',        count(*)::text FROM thefad.inventory_logs
UNION ALL SELECT 'attendance records',       count(*)::text FROM thefad.daily_time_record
UNION ALL SELECT 'overtime permits',         count(*)::text FROM thefad.overtime_permit;
