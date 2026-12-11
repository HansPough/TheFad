-- =====================================================================
--  THE FAD DATABASE  -  SETUP SCRIPT  (schema only, no data)
--  Tested on PostgreSQL 16 (the original was dumped from PostgreSQL 18.6)
--
--  Built from the group's SQL patch scripts (sql.zip, files 00 to 09) applied
--  on top of the original database, plus these group decisions:
--    * fn_payroll, users.hourly_rate, users.master_pin_code and the
--      user_otps table are NOT included (no longer used)
--    * the dev test accounts (02_dev_seed.sql) are NOT created
--    * sp_create_product takes an initial stock; fn_inventory_history has
--      product / type / staff / date filters
--
--  HOW TO USE
--    1. Create an EMPTY database (e.g.  thefad_db ) and connect to it.
--    2. Run this whole file once (pgAdmin: Query Tool > open file > F5).
--    3. Run the optional "first admin" block at the very bottom.
--
--  Safe to read top to bottom; nothing here drops anything.
--  If you already have a database built from an older version, use the
--  per-member routine files instead (they replace routines in place).
-- =====================================================================

SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;


-- ------------------------------------------------------------------------
-- STEP 1: Extension (needed for passwords and PINs: crypt, gen_salt)
-- ------------------------------------------------------------------------

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;


-- ------------------------------------------------------------------------
-- STEP 2: Schema
-- ------------------------------------------------------------------------

CREATE SCHEMA IF NOT EXISTS thefad;


-- ------------------------------------------------------------------------
-- STEP 3: Tables
-- ------------------------------------------------------------------------

CREATE TABLE thefad.change_audit (
    audit_id bigint NOT NULL,
    occurred_at timestamp without time zone DEFAULT LOCALTIMESTAMP(0) NOT NULL,
    actor text NOT NULL,
    approved_by text,
    entity text NOT NULL,
    action text NOT NULL,
    before_data jsonb,
    after_data jsonb,
    actor_name text,
    actor_role text
);

CREATE TABLE thefad.category (
    category_id integer NOT NULL,
    category_name character varying(50) NOT NULL,
    display_order integer DEFAULT 0 NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    CONSTRAINT chk_category_display_order CHECK ((display_order >= 0)),
    CONSTRAINT chk_category_name CHECK ((length(TRIM(BOTH FROM category_name)) > 0))
);

CREATE TABLE thefad.daily_time_record (
    dtr_id integer NOT NULL,
    user_id integer NOT NULL,
    time_in timestamp without time zone NOT NULL,
    time_out timestamp without time zone,
    total_hours numeric(4,2),
    status character varying(10) DEFAULT 'Present'::character varying NOT NULL,
    note character varying(200),
    shift_type character varying(10) DEFAULT 'Regular'::character varying NOT NULL,
    permit_id integer,
    scheduled_end timestamp without time zone,
    CONSTRAINT chk_dtr_hours CHECK (((total_hours IS NULL) OR ((total_hours >= (0)::numeric) AND (total_hours <= (24)::numeric)))),
    CONSTRAINT chk_dtr_status CHECK (((status)::text = ANY (ARRAY[('Present'::character varying)::text, ('Late'::character varying)::text, ('Absent'::character varying)::text]))),
    CONSTRAINT chk_dtr_time_order CHECK (((time_out IS NULL) OR (time_out > time_in))),
    CONSTRAINT daily_time_record_shift_type_check CHECK (((shift_type)::text = ANY (ARRAY[('Regular'::character varying)::text, ('Overtime'::character varying)::text])))
);

CREATE TABLE thefad.discount (
    discount_id integer NOT NULL,
    discount_name character varying(100) NOT NULL,
    discount_percentage integer DEFAULT 0 NOT NULL,
    start_date date NOT NULL,
    end_date date NOT NULL,
    is_archived boolean DEFAULT false NOT NULL,
    CONSTRAINT chk_discount_dates CHECK ((end_date >= start_date)),
    CONSTRAINT chk_discount_percentage CHECK (((discount_percentage >= 0) AND (discount_percentage <= 100)))
);

CREATE TABLE thefad.inventory_logs (
    log_id integer NOT NULL,
    product_id integer NOT NULL,
    sale_id integer,
    user_id integer NOT NULL,
    transaction_type character varying(12) NOT NULL,
    quantity_changed integer NOT NULL,
    balance_after integer NOT NULL,
    logged_at timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT chk_inv_balance CHECK ((balance_after >= 0)),
    CONSTRAINT chk_inv_qty_nonzero CHECK ((quantity_changed <> 0)),
    CONSTRAINT chk_inv_type CHECK (((transaction_type)::text = ANY (ARRAY[('IN'::character varying)::text, ('OUT'::character varying)::text, ('ADJUSTMENT'::character varying)::text, ('RETURN'::character varying)::text])))
);

CREATE TABLE thefad.management_pin (
    user_id integer NOT NULL,
    pin_hash text NOT NULL,
    failed_attempts integer DEFAULT 0 NOT NULL,
    locked_until timestamp without time zone
);

CREATE TABLE thefad.overtime_permit (
    permit_id integer NOT NULL,
    user_id integer NOT NULL,
    work_date date NOT NULL,
    start_time time without time zone NOT NULL,
    end_time time without time zone NOT NULL,
    grace_minutes integer DEFAULT 15 NOT NULL,
    note character varying(200),
    created_by integer,
    created_at timestamp without time zone DEFAULT LOCALTIMESTAMP(0) NOT NULL,
    cancelled_at timestamp without time zone,
    CONSTRAINT overtime_permit_check CHECK ((end_time > start_time)),
    CONSTRAINT overtime_permit_grace_minutes_check CHECK (((grace_minutes >= 0) AND (grace_minutes <= 120)))
);

CREATE TABLE thefad.product (
    product_id integer NOT NULL,
    product_name character varying(100) NOT NULL,
    base_price numeric(10,2) NOT NULL,
    current_price numeric(10,2) NOT NULL,
    current_stock integer DEFAULT 0 NOT NULL,
    category_id integer NOT NULL,
    discount_id integer,
    is_active boolean DEFAULT true NOT NULL,
    description text,
    size character varying(20),
    color character varying(30),
    display_name character varying(200) GENERATED ALWAYS AS (((((product_name)::text ||
CASE
    WHEN ((color IS NULL) OR ((color)::text = ''::text)) THEN ''::text
    ELSE (' - '::text || (color)::text)
END) ||
CASE
    WHEN ((size IS NULL) OR ((size)::text = ''::text)) THEN ''::text
    ELSE ((' ('::text || (size)::text) || ')'::text)
END))::character varying(200)) STORED,
    CONSTRAINT chk_product_base_price CHECK ((base_price > (0)::numeric)),
    CONSTRAINT chk_product_current_price CHECK ((current_price > (0)::numeric)),
    CONSTRAINT chk_product_stock CHECK ((current_stock >= 0))
);

CREATE TABLE thefad.product_image (
    image_id integer NOT NULL,
    mime_type character varying(30) NOT NULL,
    image_data bytea NOT NULL,
    uploaded_at timestamp without time zone DEFAULT LOCALTIMESTAMP(0) NOT NULL,
    CONSTRAINT product_image_mime_type_check CHECK (((mime_type)::text = ANY (ARRAY[('image/jpeg'::character varying)::text, ('image/png'::character varying)::text, ('image/webp'::character varying)::text])))
);

CREATE TABLE thefad.product_photo (
    product_id integer NOT NULL,
    image_id integer NOT NULL,
    sort_order integer DEFAULT 0 NOT NULL,
    removed_at timestamp without time zone
);

CREATE TABLE thefad.refund (
    refund_id integer NOT NULL,
    sale_id integer NOT NULL,
    item_id integer,
    quantity_refunded integer NOT NULL,
    refund_amount numeric(10,2) NOT NULL,
    reason text,
    refund_method character varying(10) NOT NULL,
    processed_by integer NOT NULL,
    refund_date timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT chk_refund_amount CHECK ((refund_amount > (0)::numeric)),
    CONSTRAINT chk_refund_method CHECK (((refund_method)::text = ANY (ARRAY[('Cash'::character varying)::text, ('GCash'::character varying)::text]))),
    CONSTRAINT chk_refund_qty CHECK ((quantity_refunded > 0))
);

CREATE TABLE thefad.sale_item (
    item_id integer NOT NULL,
    sale_id integer NOT NULL,
    product_id integer NOT NULL,
    discount_id integer,
    quantity integer DEFAULT 1 NOT NULL,
    base_price numeric(10,2) NOT NULL,
    unit_price_at_sale numeric(10,2) NOT NULL,
    CONSTRAINT chk_sale_item_prices CHECK (((base_price > (0)::numeric) AND (unit_price_at_sale > (0)::numeric))),
    CONSTRAINT chk_sale_item_qty CHECK ((quantity > 0))
);

CREATE TABLE thefad.sales (
    sale_id integer NOT NULL,
    user_id integer NOT NULL,
    fulfillment_type character varying(10) NOT NULL,
    customer_name character varying(100),
    customer_contact character varying(20),
    delivery_address character varying(255),
    subtotal numeric(10,2) NOT NULL,
    discount_amount numeric(10,2) DEFAULT 0.00 NOT NULL,
    total_amount numeric(10,2) NOT NULL,
    payment_method character varying(10) NOT NULL,
    order_status character varying(20) DEFAULT 'Pending'::character varying NOT NULL,
    rider_service character varying(50),
    rider_contact character varying(20),
    sale_date timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    CONSTRAINT chk_sales_amounts CHECK (((subtotal > (0)::numeric) AND (total_amount > (0)::numeric) AND (discount_amount >= (0)::numeric))),
    CONSTRAINT chk_sales_delivery_fields CHECK ((((fulfillment_type)::text = 'Walk-in'::text) OR ((customer_name IS NOT NULL) AND (customer_contact IS NOT NULL) AND (delivery_address IS NOT NULL)))),
    CONSTRAINT chk_sales_fulfillment CHECK (((fulfillment_type)::text = ANY (ARRAY[('Walk-in'::character varying)::text, ('Delivery'::character varying)::text]))),
    CONSTRAINT chk_sales_payment CHECK (((payment_method)::text = ANY (ARRAY[('Cash'::character varying)::text, ('GCash'::character varying)::text]))),
    CONSTRAINT chk_sales_status CHECK (((order_status)::text = ANY (ARRAY[('Pending'::character varying)::text, ('Out_for_Delivery'::character varying)::text, ('Completed'::character varying)::text, ('Cancelled'::character varying)::text, ('Refunded'::character varying)::text, ('Partially_Refunded'::character varying)::text])))
);

CREATE TABLE thefad.shift_setting (
    setting_id smallint DEFAULT 1 NOT NULL,
    shift_start time without time zone DEFAULT '09:00:00'::time without time zone NOT NULL,
    shift_end time without time zone DEFAULT '17:00:00'::time without time zone NOT NULL,
    grace_minutes integer DEFAULT 15 NOT NULL,
    work_days character varying(20) DEFAULT '1,2,3,4,5,6'::character varying NOT NULL,
    updated_at timestamp without time zone DEFAULT LOCALTIMESTAMP(0) NOT NULL,
    CONSTRAINT shift_setting_check CHECK ((shift_end > shift_start)),
    CONSTRAINT shift_setting_grace_minutes_check CHECK (((grace_minutes >= 0) AND (grace_minutes <= 120))),
    CONSTRAINT shift_setting_setting_id_check CHECK ((setting_id = 1))
);

CREATE TABLE thefad.users (
    user_id integer NOT NULL,
    username character varying(50) NOT NULL,
    first_name character varying(50) NOT NULL,
    middle_name character varying(50),
    last_name character varying(50) NOT NULL,
    user_type character varying(2) NOT NULL,
    password_hash character varying(255) NOT NULL,
    station character varying(50),
    inventory_section character varying(50),
    email character varying(255) DEFAULT ''::character varying NOT NULL,
    is_active boolean DEFAULT true NOT NULL,
    hired_on date DEFAULT CURRENT_DATE NOT NULL,
    CONSTRAINT chk_users_type CHECK (((user_type)::text = ANY (ARRAY[('CA'::character varying)::text, ('AD'::character varying)::text])))
);


-- ------------------------------------------------------------------------
-- STEP 4: Identity columns and sequences
-- ------------------------------------------------------------------------

ALTER TABLE thefad.category ALTER COLUMN category_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.category_category_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.change_audit ALTER COLUMN audit_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.change_audit_audit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.daily_time_record ALTER COLUMN dtr_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.daily_time_record_dtr_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.discount ALTER COLUMN discount_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.discount_discount_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.inventory_logs ALTER COLUMN log_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.inventory_logs_log_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.overtime_permit ALTER COLUMN permit_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.overtime_permit_permit_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.product_image ALTER COLUMN image_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.product_image_image_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.product ALTER COLUMN product_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.product_product_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.refund ALTER COLUMN refund_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.refund_refund_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.sale_item ALTER COLUMN item_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.sale_item_item_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.sales ALTER COLUMN sale_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.sales_sale_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE thefad.users ALTER COLUMN user_id ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME thefad.users_user_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


-- ------------------------------------------------------------------------
-- STEP 5: Primary keys and unique constraints
-- ------------------------------------------------------------------------

ALTER TABLE ONLY thefad.category
    ADD CONSTRAINT category_pkey PRIMARY KEY (category_id);

ALTER TABLE ONLY thefad.change_audit
    ADD CONSTRAINT change_audit_pkey PRIMARY KEY (audit_id);

ALTER TABLE ONLY thefad.daily_time_record
    ADD CONSTRAINT daily_time_record_pkey PRIMARY KEY (dtr_id);

ALTER TABLE ONLY thefad.discount
    ADD CONSTRAINT discount_pkey PRIMARY KEY (discount_id);

ALTER TABLE ONLY thefad.inventory_logs
    ADD CONSTRAINT inventory_logs_pkey PRIMARY KEY (log_id);

ALTER TABLE ONLY thefad.management_pin
    ADD CONSTRAINT management_pin_pkey PRIMARY KEY (user_id);

ALTER TABLE ONLY thefad.overtime_permit
    ADD CONSTRAINT overtime_permit_pkey PRIMARY KEY (permit_id);

ALTER TABLE ONLY thefad.overtime_permit
    ADD CONSTRAINT overtime_permit_user_id_work_date_key UNIQUE (user_id, work_date);

ALTER TABLE ONLY thefad.product_image
    ADD CONSTRAINT product_image_pkey PRIMARY KEY (image_id);

ALTER TABLE ONLY thefad.product_photo
    ADD CONSTRAINT product_photo_pkey PRIMARY KEY (product_id, image_id);

ALTER TABLE ONLY thefad.product
    ADD CONSTRAINT product_pkey PRIMARY KEY (product_id);

ALTER TABLE ONLY thefad.refund
    ADD CONSTRAINT refund_pkey PRIMARY KEY (refund_id);

ALTER TABLE ONLY thefad.sale_item
    ADD CONSTRAINT sale_item_pkey PRIMARY KEY (item_id);

ALTER TABLE ONLY thefad.sales
    ADD CONSTRAINT sales_pkey PRIMARY KEY (sale_id);

ALTER TABLE ONLY thefad.shift_setting
    ADD CONSTRAINT shift_setting_pkey PRIMARY KEY (setting_id);

ALTER TABLE ONLY thefad.category
    ADD CONSTRAINT uq_category_name UNIQUE (category_name);

ALTER TABLE ONLY thefad.users
    ADD CONSTRAINT uq_users_username UNIQUE (username);

ALTER TABLE ONLY thefad.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (user_id);


-- ------------------------------------------------------------------------
-- STEP 6: Indexes
-- ------------------------------------------------------------------------

CREATE INDEX attendance_due ON thefad.daily_time_record USING btree (scheduled_end) WHERE (time_out IS NULL);

CREATE INDEX change_audit_date ON thefad.change_audit USING btree (occurred_at DESC, audit_id DESC);

CREATE INDEX index_category_name ON thefad.category USING btree (category_name);

CREATE INDEX index_discount_active_range ON thefad.discount USING btree (start_date, end_date);

CREATE INDEX index_dtr_user_id ON thefad.daily_time_record USING btree (user_id);

CREATE INDEX index_inventory_logs_product_id ON thefad.inventory_logs USING btree (product_id);

CREATE INDEX index_inventory_logs_sale_id ON thefad.inventory_logs USING btree (sale_id);

CREATE INDEX index_product_category_id ON thefad.product USING btree (category_id);

CREATE INDEX index_product_discount_id ON thefad.product USING btree (discount_id);

CREATE INDEX index_product_photo_image_id ON thefad.product_photo USING btree (image_id);

CREATE INDEX index_refund_item_id ON thefad.refund USING btree (item_id);

CREATE INDEX index_refund_sale_id ON thefad.refund USING btree (sale_id);

CREATE INDEX index_sale_item_product_id ON thefad.sale_item USING btree (product_id);

CREATE INDEX index_sale_item_sale_id ON thefad.sale_item USING btree (sale_id);

CREATE INDEX index_sales_order_status ON thefad.sales USING btree (order_status);

CREATE INDEX index_sales_user_id ON thefad.sales USING btree (user_id);


-- ------------------------------------------------------------------------
-- STEP 7: Foreign keys
-- ------------------------------------------------------------------------

ALTER TABLE ONLY thefad.daily_time_record
    ADD CONSTRAINT daily_time_record_permit_id_fkey FOREIGN KEY (permit_id) REFERENCES thefad.overtime_permit(permit_id);

ALTER TABLE ONLY thefad.daily_time_record
    ADD CONSTRAINT daily_time_record_user_id_fkey FOREIGN KEY (user_id) REFERENCES thefad.users(user_id);

ALTER TABLE ONLY thefad.inventory_logs
    ADD CONSTRAINT inventory_logs_product_id_fkey FOREIGN KEY (product_id) REFERENCES thefad.product(product_id);

ALTER TABLE ONLY thefad.inventory_logs
    ADD CONSTRAINT inventory_logs_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES thefad.sales(sale_id);

ALTER TABLE ONLY thefad.inventory_logs
    ADD CONSTRAINT inventory_logs_user_id_fkey FOREIGN KEY (user_id) REFERENCES thefad.users(user_id);

ALTER TABLE ONLY thefad.management_pin
    ADD CONSTRAINT management_pin_user_id_fkey FOREIGN KEY (user_id) REFERENCES thefad.users(user_id);

ALTER TABLE ONLY thefad.overtime_permit
    ADD CONSTRAINT overtime_permit_created_by_fkey FOREIGN KEY (created_by) REFERENCES thefad.users(user_id);

ALTER TABLE ONLY thefad.overtime_permit
    ADD CONSTRAINT overtime_permit_user_id_fkey FOREIGN KEY (user_id) REFERENCES thefad.users(user_id);

ALTER TABLE ONLY thefad.product
    ADD CONSTRAINT product_category_id_fkey FOREIGN KEY (category_id) REFERENCES thefad.category(category_id);

ALTER TABLE ONLY thefad.product
    ADD CONSTRAINT product_discount_id_fkey FOREIGN KEY (discount_id) REFERENCES thefad.discount(discount_id);

ALTER TABLE ONLY thefad.product_photo
    ADD CONSTRAINT product_photo_image_id_fkey FOREIGN KEY (image_id) REFERENCES thefad.product_image(image_id) ON DELETE CASCADE;

ALTER TABLE ONLY thefad.product_photo
    ADD CONSTRAINT product_photo_product_id_fkey FOREIGN KEY (product_id) REFERENCES thefad.product(product_id) ON DELETE CASCADE;

ALTER TABLE ONLY thefad.refund
    ADD CONSTRAINT refund_item_id_fkey FOREIGN KEY (item_id) REFERENCES thefad.sale_item(item_id);

ALTER TABLE ONLY thefad.refund
    ADD CONSTRAINT refund_processed_by_fkey FOREIGN KEY (processed_by) REFERENCES thefad.users(user_id);

ALTER TABLE ONLY thefad.refund
    ADD CONSTRAINT refund_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES thefad.sales(sale_id);

ALTER TABLE ONLY thefad.sale_item
    ADD CONSTRAINT sale_item_discount_id_fkey FOREIGN KEY (discount_id) REFERENCES thefad.discount(discount_id);

ALTER TABLE ONLY thefad.sale_item
    ADD CONSTRAINT sale_item_product_id_fkey FOREIGN KEY (product_id) REFERENCES thefad.product(product_id);

ALTER TABLE ONLY thefad.sale_item
    ADD CONSTRAINT sale_item_sale_id_fkey FOREIGN KEY (sale_id) REFERENCES thefad.sales(sale_id);

ALTER TABLE ONLY thefad.sales
    ADD CONSTRAINT sales_user_id_fkey FOREIGN KEY (user_id) REFERENCES thefad.users(user_id);


-- ------------------------------------------------------------------------
-- STEP 8: Functions
-- ------------------------------------------------------------------------

CREATE FUNCTION thefad.fn_apply_stock_change(p_product_id integer, p_user_id integer, p_type character varying, p_delta integer, p_sale_id integer DEFAULT NULL::integer) RETURNS integer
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


--

CREATE FUNCTION thefad.fn_attendance_board(p_start date, p_end date, p_user_id integer, p_work_days text) RETURNS TABLE(dtr_id integer, user_id integer, full_name text, work_day date, shift_type text, time_in timestamp without time zone, time_out timestamp without time zone, total_hours numeric, overtime_hours numeric, status text, note character varying)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
DECLARE
    v_days INT[] := string_to_array(COALESCE(NULLIF(p_work_days, ''), '1,2,3,4,5,6,7'), ',')::int[];
BEGIN
    RETURN QUERY
    SELECT t.dtr_id, t.user_id, u.first_name || ' ' || u.last_name, t.time_in::date, t.shift_type::text,
           t.time_in, t.time_out, t.total_hours,
           CASE WHEN t.shift_type = 'Overtime' THEN COALESCE(t.total_hours, 0) ELSE 0 END,
           t.status::text, t.note
      FROM thefad.daily_time_record t
      JOIN thefad.users u ON u.user_id = t.user_id
     WHERE t.time_in::date BETWEEN p_start AND p_end
       AND (p_user_id IS NULL OR t.user_id = p_user_id)
    UNION ALL
    SELECT NULL::int, s.user_id, s.first_name || ' ' || s.last_name, d.wd, 'Regular'::text,
           NULL::timestamp, NULL::timestamp, NULL::numeric, NULL::numeric,
           CASE WHEN d.wd = CURRENT_DATE THEN 'Not in yet' ELSE 'Absent' END, NULL::varchar
      FROM thefad.users s
     CROSS JOIN (SELECT g::date AS wd FROM generate_series(p_start, p_end, INTERVAL '1 day') AS g) d
     WHERE s.is_active
       AND (p_user_id IS NULL OR s.user_id = p_user_id)
       AND d.wd >= s.hired_on AND d.wd <= CURRENT_DATE
       AND EXTRACT(ISODOW FROM d.wd)::int = ANY (v_days)
       AND NOT EXISTS (SELECT 1 FROM thefad.daily_time_record x
                        WHERE x.user_id = s.user_id AND x.shift_type = 'Regular' AND x.time_in::date = d.wd)
    ORDER BY 4 DESC, 3, 5 DESC;
END;
$$;


--

CREATE FUNCTION thefad.fn_attendance_window() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    IF NEW.scheduled_end IS NULL THEN
        IF NEW.shift_type = 'Overtime' THEN
            SELECT work_date + end_time INTO NEW.scheduled_end FROM overtime_permit WHERE permit_id = NEW.permit_id;
        ELSE
            SELECT NEW.time_in::date + shift_end INTO NEW.scheduled_end FROM shift_setting WHERE setting_id = 1;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;


--

CREATE FUNCTION thefad.fn_audit_change() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE v_old JSONB; v_new JSONB; v_actor TEXT; v_name TEXT; v_role TEXT;
BEGIN
    IF TG_OP <> 'INSERT' THEN v_old := fn_audit_snapshot(to_jsonb(OLD)); END IF;
    IF TG_OP <> 'DELETE' THEN v_new := fn_audit_snapshot(to_jsonb(NEW)); END IF;
    IF TG_OP = 'UPDATE' AND v_old = v_new AND (TG_TABLE_NAME <> 'users' OR to_jsonb(OLD) = to_jsonb(NEW)) THEN RETURN NEW; END IF;
    IF TG_TABLE_NAME = 'product' AND NULLIF(current_setting('app.stock_receipt', true), '') IS NOT NULL THEN
        v_new := v_new || jsonb_build_object('sale_id', current_setting('app.stock_receipt')::int);
    END IF;
    v_actor := COALESCE(NULLIF(current_setting('app.current_user', true), ''), 'system');
    SELECT concat_ws(' ', first_name, last_name), user_type INTO v_name, v_role FROM users WHERE username=v_actor;
    INSERT INTO change_audit(actor, approved_by, entity, action, before_data, after_data, actor_name, actor_role)
    VALUES (v_actor, NULLIF(current_setting('app.approved_by', true), ''), TG_TABLE_NAME, TG_OP,
            v_old, v_new, v_name, v_role);
    RETURN COALESCE(NEW, OLD);
END;
$$;


--

CREATE FUNCTION thefad.fn_audit_identity() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    SELECT concat_ws(' ', first_name, last_name), user_type INTO NEW.actor_name, NEW.actor_role
    FROM users WHERE username=NEW.actor;
    RETURN NEW;
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--

CREATE FUNCTION thefad.fn_audit_logs(p_start date, p_end date, p_actor text, p_entity text, p_action text, p_offset integer) RETURNS SETOF thefad.change_audit
    LANGUAGE sql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
    SELECT * FROM change_audit WHERE occurred_at >= p_start AND occurred_at < p_end + 1
      AND (p_actor IS NULL OR actor ILIKE '%' || p_actor || '%')
      AND (p_entity IS NULL OR entity = p_entity) AND (p_action IS NULL OR action = p_action)
    ORDER BY occurred_at DESC, audit_id DESC LIMIT 51 OFFSET GREATEST(0, p_offset);
$$;


--

CREATE FUNCTION thefad.fn_search_audit_logs(p_start date, p_end date, p_actor text, p_entity text, p_action text, p_search text, p_offset integer) RETURNS SETOF thefad.change_audit
    LANGUAGE sql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
    SELECT * FROM change_audit WHERE occurred_at >= p_start AND occurred_at < p_end + 1
      AND (p_actor IS NULL OR actor ILIKE '%' || p_actor || '%')
      AND (p_entity IS NULL OR entity = p_entity) AND (p_action IS NULL OR action = p_action)
      AND (p_search IS NULL
           OR actor ILIKE '%' || p_search || '%'
           OR COALESCE(actor_name, '') ILIKE '%' || p_search || '%')
    ORDER BY occurred_at DESC, audit_id DESC LIMIT 51 OFFSET GREATEST(0, p_offset);
$$;


--

CREATE FUNCTION thefad.fn_audit_snapshot(p_row jsonb) RETURNS jsonb
    LANGUAGE sql IMMUTABLE
    AS $$
    SELECT COALESCE(jsonb_object_agg(key, value), '{}'::jsonb)
    FROM jsonb_each(p_row)
    WHERE key !~* '(password|passwd|pin|secret|token|image_data)';
$$;


--

CREATE FUNCTION thefad.fn_close_expired_shifts() RETURNS integer
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE v_count INT;
BEGIN
    UPDATE daily_time_record SET time_out = scheduled_end,
        total_hours = round(GREATEST(0, EXTRACT(EPOCH FROM (scheduled_end - time_in))) / 3600, 2),
        note = left(concat_ws('; ', NULLIF(note, ''), 'Automatically closed at scheduled end'), 200)
    WHERE time_out IS NULL AND scheduled_end <= LOCALTIMESTAMP(0);
    GET DIAGNOSTICS v_count = ROW_COUNT;
    RETURN v_count;
END;
$$;


--

CREATE FUNCTION thefad.fn_dashboard_summary(p_threshold integer DEFAULT 5) RETURNS TABLE(sales_today numeric, orders_today bigint, pending_deliveries bigint, low_stock bigint, active_promos bigint, refunds_today numeric, staff_clocked_in bigint)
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


--

CREATE FUNCTION thefad.fn_discount_product_names(p_discount_id integer) RETURNS TABLE(product_name character varying, variants bigint)
    LANGUAGE sql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
    SELECT p.product_name, count(*)::BIGINT
      FROM thefad.product p
     WHERE p.discount_id = p_discount_id
     GROUP BY p.product_name
     ORDER BY p.product_name;
$$;


--

CREATE FUNCTION thefad.fn_discount_products(p_discount_id integer) RETURNS TABLE(product_id integer, product_name character varying, base_price numeric, current_price numeric)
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


--

CREATE FUNCTION thefad.fn_effective_price(p_product_id integer) RETURNS numeric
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


--

CREATE FUNCTION thefad.fn_get_discount(p_discount_id integer) RETURNS TABLE(discount_id integer, discount_name character varying, discount_percentage integer, start_date date, end_date date, status text)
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


--

CREATE FUNCTION thefad.fn_get_deactivated_discount(p_discount_id integer) RETURNS TABLE(discount_id integer, discount_name character varying, discount_percentage integer, start_date date, end_date date, status text)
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


--

CREATE FUNCTION thefad.fn_get_image(p_image_id integer) RETURNS TABLE(mime_type character varying, image_data bytea)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY SELECT i.mime_type, i.image_data FROM thefad.product_image i WHERE i.image_id = p_image_id;
END;
$$;


--

CREATE FUNCTION thefad.fn_get_overtime(p_permit_id integer) RETURNS TABLE(permit_id integer, user_id integer, full_name text, work_date date, start_time time without time zone, end_time time without time zone, grace_minutes integer, note character varying, started boolean)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT p.permit_id, p.user_id, u.first_name || ' ' || u.last_name, p.work_date, p.start_time, p.end_time,
           p.grace_minutes, p.note,
           EXISTS (SELECT 1 FROM thefad.daily_time_record t WHERE t.permit_id = p.permit_id)
      FROM thefad.overtime_permit p JOIN thefad.users u ON u.user_id = p.user_id
     WHERE p.permit_id = p_permit_id;
END;
$$;


--

CREATE FUNCTION thefad.fn_get_product(p_product_id integer) RETURNS TABLE(product_id integer, product_name character varying, color character varying, size character varying, description text, image_id integer, base_price numeric, category_id integer, current_stock integer, is_active boolean)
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


--

CREATE FUNCTION thefad.fn_get_sale(p_sale_id integer) RETURNS TABLE(sale_id integer, user_id integer, cashier text, sale_date timestamp without time zone, fulfillment_type character varying, customer_name character varying, customer_contact character varying, delivery_address character varying, subtotal numeric, discount_amount numeric, total_amount numeric, payment_method character varying, order_status character varying, rider_service character varying, rider_contact character varying)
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


--

CREATE FUNCTION thefad.fn_get_shift(p_dtr_id integer) RETURNS TABLE(dtr_id integer, user_id integer, full_name text, time_in timestamp without time zone, time_out timestamp without time zone, status character varying, note character varying)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT t.dtr_id, t.user_id, u.first_name || ' ' || u.last_name, t.time_in, t.time_out, t.status, t.note
      FROM thefad.daily_time_record t JOIN thefad.users u ON u.user_id = t.user_id
     WHERE t.dtr_id = p_dtr_id AND t.shift_type = 'Regular';
END;
$$;


--

CREATE FUNCTION thefad.fn_get_shift_setting() RETURNS TABLE(shift_start time without time zone, shift_end time without time zone, grace_minutes integer, shift_hours numeric, work_days character varying)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT s.shift_start, s.shift_end, s.grace_minutes,
           round(EXTRACT(EPOCH FROM (s.shift_end - s.shift_start)) / 3600.0, 2),
           s.work_days
      FROM thefad.shift_setting s WHERE s.setting_id = 1;
END;
$$;


--

CREATE FUNCTION thefad.fn_get_staff(p_user_id integer) RETURNS TABLE(user_id integer, username character varying, first_name character varying, last_name character varying, user_type character varying, email character varying, station character varying, is_active boolean, hired_on date)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT u.user_id, u.username, u.first_name, u.last_name, u.user_type, u.email, u.station, u.is_active,
           u.hired_on
      FROM thefad.users u WHERE u.user_id = p_user_id;
END;
$$;


--

CREATE FUNCTION thefad.fn_inventory_history(p_product_id integer DEFAULT NULL::integer, p_limit integer DEFAULT 100, p_type character varying DEFAULT NULL::character varying, p_user_id integer DEFAULT NULL::integer, p_start date DEFAULT NULL::date, p_end date DEFAULT NULL::date) RETURNS TABLE(log_id integer, logged_at timestamp without time zone, product_id integer, product_name character varying, transaction_type character varying, quantity_changed integer, balance_after integer, sale_id integer, staff_name text)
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


--

CREATE FUNCTION thefad.fn_list_categories(p_include_inactive boolean DEFAULT false) RETURNS TABLE(category_id integer, category_name character varying, display_order integer, product_count bigint, is_active boolean)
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


--

CREATE FUNCTION thefad.fn_list_discounts() RETURNS TABLE(discount_id integer, discount_name character varying, discount_percentage integer, start_date date, end_date date, status text, products_linked bigint, linked_products text)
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


--

CREATE FUNCTION thefad.fn_list_deactivated_discounts() RETURNS TABLE(discount_id integer, discount_name character varying, discount_percentage integer, start_date date, end_date date, status text, products_linked bigint, linked_products text)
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


--

CREATE FUNCTION thefad.fn_list_inventory(p_search text DEFAULT NULL::text, p_low_only boolean DEFAULT false, p_threshold integer DEFAULT 5) RETURNS TABLE(product_id integer, product_name character varying, category_name character varying, current_stock integer, is_active boolean, is_low boolean)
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


--

CREATE FUNCTION thefad.fn_list_overtime(p_start date, p_end date) RETURNS TABLE(permit_id integer, user_id integer, full_name text, work_date date, start_time time without time zone, end_time time without time zone, grace_minutes integer, note character varying, status text, hours_worked numeric)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT p.permit_id, p.user_id, u.first_name || ' ' || u.last_name, p.work_date, p.start_time, p.end_time,
           p.grace_minutes, p.note,
           CASE WHEN p.cancelled_at IS NOT NULL THEN 'Cancelled'
                WHEN t.dtr_id IS NOT NULL AND t.time_out IS NULL THEN 'In progress'
                WHEN t.dtr_id IS NOT NULL THEN 'Done'
                WHEN (p.work_date + p.end_time) < LOCALTIMESTAMP THEN 'Not used'
                ELSE 'Allowed' END,
           t.total_hours
      FROM thefad.overtime_permit p
      JOIN thefad.users u ON u.user_id = p.user_id
      LEFT JOIN thefad.daily_time_record t ON t.permit_id = p.permit_id
     WHERE p.work_date BETWEEN p_start AND p_end
     ORDER BY p.work_date DESC, 3;
END;
$$;


--

CREATE FUNCTION thefad.fn_list_product_photos(p_product_id integer) RETURNS TABLE(image_id integer, sort_order integer)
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


--

CREATE FUNCTION thefad.fn_list_products(p_search text DEFAULT NULL::text, p_category_id integer DEFAULT NULL::integer, p_include_inactive boolean DEFAULT false) RETURNS TABLE(product_id integer, product_name character varying, color character varying, size character varying, display_name character varying, description text, image_id integer, base_price numeric, current_price numeric, current_stock integer, category_id integer, category_name character varying, discount_name character varying, discount_percentage integer, is_active boolean)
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


--

CREATE FUNCTION thefad.fn_list_refunds(p_start date, p_end date) RETURNS TABLE(refund_id integer, refund_date timestamp without time zone, sale_id integer, product_name character varying, quantity_refunded integer, refund_amount numeric, refund_method character varying, reason text, processed_by text)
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


--

CREATE FUNCTION thefad.fn_list_sales(p_start date, p_end date, p_status character varying DEFAULT NULL::character varying) RETURNS TABLE(sale_id integer, sale_date timestamp without time zone, cashier text, fulfillment_type character varying, customer_name character varying, payment_method character varying, total_amount numeric, order_status character varying, item_count bigint)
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


--

CREATE FUNCTION thefad.fn_list_staff() RETURNS TABLE(user_id integer, username character varying, first_name character varying, last_name character varying, user_type character varying, email character varying, station character varying, is_active boolean, clocked_in boolean, hired_on date)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT u.user_id, u.username, u.first_name, u.last_name, u.user_type, u.email, u.station, u.is_active,
           EXISTS (SELECT 1 FROM thefad.daily_time_record t
                    WHERE t.user_id = u.user_id AND t.time_out IS NULL),
           u.hired_on
      FROM thefad.users u
     ORDER BY u.is_active DESC, u.user_type, u.last_name, u.first_name;
END;
$$;


--

CREATE FUNCTION thefad.fn_list_variants(p_product_id integer) RETURNS TABLE(product_id integer, color character varying, size character varying, base_price numeric, current_price numeric, current_stock integer, is_active boolean, image_id integer)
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


--

CREATE FUNCTION thefad.fn_login_user(p_username character varying, p_password text) RETURNS TABLE(user_id integer, username character varying, first_name character varying, last_name character varying, user_type character varying)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT u.user_id, u.username, u.first_name, u.last_name, u.user_type
      FROM thefad.users u
     WHERE u.username = p_username
       AND u.is_active
       AND u.password_hash = crypt(p_password, u.password_hash);
END;
$$;


--

CREATE FUNCTION thefad.fn_my_attendance(p_user_id integer, p_limit integer) RETURNS TABLE(dtr_id integer, shift_type character varying, time_in timestamp without time zone, time_out timestamp without time zone, total_hours numeric, overtime_hours numeric, status character varying, note character varying)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT t.dtr_id, t.shift_type, t.time_in, t.time_out, t.total_hours,
           CASE WHEN t.shift_type = 'Overtime' THEN COALESCE(t.total_hours, 0) ELSE 0 END,
           t.status, t.note
      FROM thefad.daily_time_record t
     WHERE t.user_id = p_user_id
     ORDER BY t.time_in DESC
     LIMIT p_limit;
END;
$$;


--

CREATE FUNCTION thefad.fn_my_overtime(p_user_id integer) RETURNS TABLE(permit_id integer, work_date date, start_time time without time zone, end_time time without time zone, grace_minutes integer, note character varying, dtr_id integer, time_in timestamp without time zone, time_out timestamp without time zone)
    LANGUAGE plpgsql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
#variable_conflict use_column
BEGIN
    RETURN QUERY
    SELECT p.permit_id, p.work_date, p.start_time, p.end_time, p.grace_minutes, p.note,
           t.dtr_id, t.time_in, t.time_out
      FROM thefad.overtime_permit p
      LEFT JOIN thefad.daily_time_record t ON t.permit_id = p.permit_id
     WHERE p.user_id = p_user_id AND p.work_date >= CURRENT_DATE AND p.cancelled_at IS NULL
     ORDER BY p.work_date;
END;
$$;


--

CREATE FUNCTION thefad.fn_overtime_guard() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    PERFORM 1 FROM users WHERE user_id=NEW.user_id AND is_active FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Staff account is inactive.'; END IF;
    IF NEW.time_out IS NULL AND EXISTS(SELECT 1 FROM daily_time_record WHERE user_id=NEW.user_id AND time_out IS NULL) THEN RAISE EXCEPTION 'You are already clocked in.'; END IF;
    IF NEW.permit_id IS NOT NULL AND EXISTS(SELECT 1 FROM daily_time_record WHERE permit_id=NEW.permit_id) THEN RAISE EXCEPTION 'Overtime was already recorded.'; END IF;
    RETURN NEW;
END;
$$;


--

CREATE FUNCTION thefad.fn_permit_window_guard() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_days  TEXT;
    v_start TIME;
    v_end   TIME;
BEGIN
    SELECT shift_start, shift_end, COALESCE(NULLIF(work_days, ''), '1,2,3,4,5,6')
      INTO v_start, v_end, v_days FROM shift_setting WHERE setting_id = 1;
    IF EXTRACT(ISODOW FROM NEW.work_date)::int = ANY (string_to_array(v_days, ',')::int[])
      AND NEW.start_time < v_end AND NEW.end_time > v_start THEN
        RAISE EXCEPTION 'Overtime cannot overlap the regular shift.';
    END IF;
    RETURN NEW;
END;
$$;


--

CREATE FUNCTION thefad.fn_refund_report(p_start date, p_end date) RETURNS TABLE(refund_method character varying, refund_count bigint, units_refunded bigint, total_refunded numeric, gross_sales numeric, net_sales numeric)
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


--

CREATE FUNCTION thefad.fn_reject_audit_mutation() RETURNS trigger
    LANGUAGE plpgsql
    AS $$ BEGIN RAISE EXCEPTION 'Audit history cannot be edited or deleted.'; END $$;


--

CREATE FUNCTION thefad.fn_sale_items(p_sale_id integer) RETURNS TABLE(item_id integer, product_id integer, product_name character varying, quantity integer, base_price numeric, unit_price_at_sale numeric, line_total numeric, discount_name character varying, quantity_refunded bigint)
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


--

CREATE FUNCTION thefad.fn_sales_by_day(p_days integer DEFAULT 7) RETURNS TABLE(sale_day date, total_sales numeric, order_count bigint)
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


--

CREATE FUNCTION thefad.fn_staff_access(p_user_id integer) RETURNS TABLE(active boolean, allowed boolean, can_clock_in boolean, shop_now timestamp without time zone, shift_end timestamp without time zone, user_type character varying)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE v_now TIMESTAMP := LOCALTIMESTAMP(0); v_start TIMESTAMP; v_end TIMESTAMP; v_days TEXT; v_work BOOLEAN;
BEGIN
    PERFORM fn_close_expired_shifts();
    SELECT v_now::date + s.shift_start, v_now::date + s.shift_end, COALESCE(NULLIF(s.work_days, ''), '1,2,3,4,5,6')
      INTO v_start, v_end, v_days FROM shift_setting s WHERE setting_id = 1;
    v_work := EXTRACT(ISODOW FROM v_now)::int = ANY (string_to_array(v_days, ',')::int[]);
    RETURN QUERY SELECT u.is_active,
      u.is_active AND (
        u.user_type = 'AD'
        OR EXISTS(SELECT 1 FROM daily_time_record t WHERE t.user_id = u.user_id
             AND t.time_out IS NULL AND v_now >= t.time_in AND v_now < t.scheduled_end)
      ),
      u.is_active AND v_work AND v_now >= v_start AND v_now < v_end
           AND NOT EXISTS(SELECT 1 FROM daily_time_record t WHERE t.user_id=u.user_id AND t.shift_type='Regular' AND t.time_in::date=v_now::date),
      v_now, COALESCE((SELECT t.scheduled_end FROM daily_time_record t WHERE t.user_id=u.user_id AND t.shift_type='Regular' AND t.time_out IS NULL LIMIT 1),v_end), u.user_type FROM users u WHERE u.user_id = p_user_id;
END;
$$;


--

CREATE FUNCTION thefad.fn_top_products(p_days integer DEFAULT 7, p_limit integer DEFAULT 5) RETURNS TABLE(product_name character varying, units bigint, revenue numeric)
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


--

CREATE FUNCTION thefad.fn_verify_management_pin(p_username text, p_pin text) RETURNS TABLE(verified boolean)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE v_pin management_pin%ROWTYPE; v_user INT;
BEGIN
    SELECT user_id INTO v_user FROM users WHERE username=p_username AND is_active AND user_type='AD';
    SELECT * INTO v_pin FROM management_pin WHERE user_id=v_user;
    IF NOT FOUND THEN RETURN QUERY SELECT FALSE; RETURN; END IF;
    IF v_pin.locked_until IS NOT NULL AND v_pin.locked_until > LOCALTIMESTAMP THEN
        RETURN QUERY SELECT FALSE; RETURN;
    END IF;
    IF COALESCE(v_pin.pin_hash = crypt(p_pin,v_pin.pin_hash),FALSE) THEN
        UPDATE management_pin SET failed_attempts=0, locked_until=NULL WHERE user_id=v_user;
        RETURN QUERY SELECT TRUE;
    ELSE
        UPDATE management_pin
           SET failed_attempts=v_pin.failed_attempts+1,
               locked_until=CASE WHEN v_pin.failed_attempts+1 >= 5
                                 THEN LOCALTIMESTAMP + INTERVAL '5 minutes' END
         WHERE user_id=v_user;
        RETURN QUERY SELECT FALSE;
    END IF;
END;
$$;


--


-- ------------------------------------------------------------------------
-- STEP 9: Stored procedures
-- ------------------------------------------------------------------------

CREATE PROCEDURE thefad.sp_add_product_photo(IN p_product_id integer, IN p_mime character varying, IN p_data bytea, IN p_apply_all boolean, INOUT p_image_id integer)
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


--

CREATE PROCEDURE thefad.sp_add_variant(IN p_product_id integer, IN p_size character varying, IN p_color character varying, INOUT p_new_id integer)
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


--

CREATE PROCEDURE thefad.sp_adjust_stock(IN p_user_id integer, IN p_product_id integer, IN p_new_count integer, INOUT p_balance integer)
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


--

CREATE PROCEDURE thefad.sp_allow_overtime(IN p_admin_id integer, IN p_user_id integer, IN p_work_date date, IN p_start time without time zone, IN p_end time without time zone, IN p_grace_minutes integer, IN p_note character varying, INOUT p_permit_id integer)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM thefad.users WHERE user_id = p_user_id AND is_active) THEN
        RAISE EXCEPTION 'Choose a staff member.';
    END IF;
    IF p_work_date IS NULL OR p_work_date < CURRENT_DATE THEN
        RAISE EXCEPTION 'Choose today or a later date.';
    END IF;
    IF p_start IS NULL OR p_end IS NULL OR p_end <= p_start THEN
        RAISE EXCEPTION 'The overtime time out must be after the time in.';
    END IF;
    IF EXTRACT(EPOCH FROM (p_end - p_start)) / 3600.0 > 8 THEN
        RAISE EXCEPTION 'Overtime can be at most 8 hours.';
    END IF;
    IF COALESCE(p_grace_minutes, 0) NOT BETWEEN 0 AND 120 THEN
        RAISE EXCEPTION 'Grace period must be between 0 and 120 minutes.';
    END IF;
    INSERT INTO thefad.overtime_permit (user_id, work_date, start_time, end_time, grace_minutes, note, created_by)
    VALUES (p_user_id, p_work_date, p_start, p_end,
            COALESCE(p_grace_minutes, (SELECT s.grace_minutes FROM thefad.shift_setting s WHERE s.setting_id = 1), 15),
            NULLIF(trim(p_note), ''), p_admin_id)
    RETURNING permit_id INTO p_permit_id;
EXCEPTION WHEN unique_violation THEN
    -- A cancelled permit still occupies the day, so allowing it again restores that row.
    UPDATE thefad.overtime_permit p
       SET start_time = p_start, end_time = p_end,
           grace_minutes = COALESCE(p_grace_minutes, p.grace_minutes),
           note = NULLIF(trim(p_note), ''), created_by = p_admin_id,
           created_at = LOCALTIMESTAMP, cancelled_at = NULL
     WHERE p.user_id = p_user_id AND p.work_date = p_work_date AND p.cancelled_at IS NOT NULL
     RETURNING p.permit_id INTO p_permit_id;
    IF p_permit_id IS NULL THEN
        RAISE EXCEPTION 'That person already has overtime on that day. Edit it instead.';
    END IF;
END;
$$;


--

CREATE PROCEDURE thefad.sp_apply_discount(IN p_discount_id integer, IN p_scope character varying, IN p_product_id integer, IN p_category_id integer, INOUT p_products_updated integer)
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


--

CREATE PROCEDURE thefad.sp_cancel_overtime(IN p_permit_id integer)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    PERFORM 1 FROM thefad.overtime_permit WHERE permit_id = p_permit_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Overtime not found.';
    END IF;
    IF EXISTS (SELECT 1 FROM thefad.daily_time_record WHERE permit_id = p_permit_id) THEN
        RAISE EXCEPTION 'This overtime has already started, so it cannot be cancelled.';
    END IF;
    UPDATE thefad.overtime_permit SET cancelled_at = LOCALTIMESTAMP
     WHERE permit_id = p_permit_id AND cancelled_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'This overtime is already cancelled.';
    END IF;
END;
$$;


--

CREATE PROCEDURE thefad.sp_clear_product_discount(IN p_product_id integer)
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


--

CREATE PROCEDURE thefad.sp_clock_in(IN p_user_id integer, INOUT p_dtr_id integer)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE v_access RECORD; v_start TIME; v_grace INT;
BEGIN
    PERFORM 1 FROM users WHERE user_id = p_user_id FOR UPDATE;
    SELECT * INTO v_access FROM fn_staff_access(p_user_id);
    IF NOT COALESCE(v_access.can_clock_in, FALSE) THEN RAISE EXCEPTION 'Clock in is available once per workday, during the scheduled shift only.'; END IF;
    IF EXISTS(SELECT 1 FROM daily_time_record WHERE user_id=p_user_id AND time_out IS NULL) THEN RAISE EXCEPTION 'Close your current shift first.'; END IF;
    SELECT shift_start, grace_minutes INTO v_start, v_grace FROM shift_setting WHERE setting_id=1;
    INSERT INTO daily_time_record(user_id, time_in, status, scheduled_end)
    VALUES(p_user_id, v_access.shop_now, CASE WHEN v_access.shop_now::time > v_start + make_interval(mins=>v_grace) THEN 'Late' ELSE 'Present' END, v_access.shift_end)
    RETURNING dtr_id INTO p_dtr_id;
END;
$$;


--

CREATE PROCEDURE thefad.sp_clock_out(IN p_user_id integer, IN p_time_out timestamp without time zone, INOUT p_dtr_id integer)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    IF p_time_out IS NOT NULL THEN RAISE EXCEPTION 'Ask an admin to correct attendance with a reason.'; END IF;
    PERFORM fn_close_expired_shifts();
    SELECT dtr_id INTO p_dtr_id FROM daily_time_record WHERE user_id=p_user_id AND shift_type='Regular'
      AND time_in::date=CURRENT_DATE AND time_out IS NOT NULL ORDER BY dtr_id DESC LIMIT 1;
    IF p_dtr_id IS NULL THEN RAISE EXCEPTION 'Your shift closes automatically at the scheduled end. Ask an admin for corrections.'; END IF;
END;
$$;


--

CREATE PROCEDURE thefad.sp_create_category(IN p_category_name character varying, IN p_display_order integer, INOUT p_category_id integer)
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


--

CREATE PROCEDURE thefad.sp_create_discount(IN p_name character varying, IN p_percent integer, IN p_start date, IN p_end date, IN p_scope character varying, IN p_product_id integer, IN p_category_id integer, INOUT p_discount_id integer)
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


--

CREATE PROCEDURE thefad.sp_create_product(IN p_product_name character varying, IN p_base_price numeric, IN p_category_id integer, IN p_description text, IN p_sizes text, IN p_colors text, IN p_image_mimes text[], IN p_image_datas bytea[], IN p_initial_stock integer, IN p_user_id integer, INOUT p_product_id integer)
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


--

CREATE PROCEDURE thefad.sp_create_sale(IN p_user_id integer, IN p_fulfillment_type character varying, IN p_payment_method character varying, IN p_customer_name character varying, IN p_customer_contact character varying, IN p_delivery_address character varying, IN p_items jsonb, INOUT p_sale_id integer)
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


--

CREATE PROCEDURE thefad.sp_create_staff(IN p_username character varying, IN p_password text, IN p_first_name character varying, IN p_middle_name character varying, IN p_last_name character varying, IN p_user_type character varying, IN p_email character varying, IN p_station character varying, IN p_hired_on date, INOUT p_user_id integer)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    IF p_username IS NULL OR length(trim(p_username)) < 3 THEN
        RAISE EXCEPTION 'Username must be at least 3 characters.';
    END IF;
    IF p_password IS NULL OR length(p_password) < 8 THEN
        RAISE EXCEPTION 'Password must be at least 8 characters.';
    END IF;
    IF p_first_name IS NULL OR length(trim(p_first_name)) = 0
       OR p_last_name IS NULL OR length(trim(p_last_name)) = 0 THEN
        RAISE EXCEPTION 'First and last name are required.';
    END IF;
    IF p_user_type NOT IN ('CA', 'AD') THEN
        RAISE EXCEPTION 'Role must be Cashier or Admin.';
    END IF;
    IF p_email IS NULL OR position('@' IN p_email) = 0 THEN
        RAISE EXCEPTION 'Enter a valid email address.';
    END IF;
    IF p_hired_on > CURRENT_DATE THEN
        RAISE EXCEPTION 'The start date cannot be in the future.';
    END IF;

    INSERT INTO thefad.users (username, first_name, middle_name, last_name, user_type, password_hash, email, station, hired_on)
    VALUES (trim(p_username), trim(p_first_name), NULLIF(trim(p_middle_name), ''), trim(p_last_name), p_user_type,
            crypt(p_password, gen_salt('bf')), trim(p_email), NULLIF(trim(p_station), ''),
            COALESCE(p_hired_on, CURRENT_DATE))
    RETURNING user_id INTO p_user_id;
EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'That username or email is already in use.';
END;
$$;


--

CREATE PROCEDURE thefad.sp_delete_category(IN p_category_id integer)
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

CREATE PROCEDURE thefad.sp_set_category_active(IN p_category_id integer, IN p_active boolean)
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


--

CREATE PROCEDURE thefad.sp_delete_unused_discount(IN p_discount_id integer)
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

CREATE PROCEDURE thefad.sp_restore_discount(IN p_discount_id integer)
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


--

CREATE PROCEDURE thefad.sp_expire_promos(INOUT p_cleared integer)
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


--

CREATE PROCEDURE thefad.sp_overtime_in(IN p_user_id integer, INOUT p_dtr_id integer)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_p     thefad.overtime_permit%ROWTYPE;
    v_now   TIMESTAMP := LOCALTIMESTAMP(0);
    v_start TIMESTAMP;
    v_end   TIMESTAMP;
BEGIN
    SELECT * INTO v_p FROM thefad.overtime_permit p
     WHERE p.user_id = p_user_id AND p.work_date = v_now::date AND p.cancelled_at IS NULL;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'You have no overtime allowed today.';
    END IF;
    v_start := v_p.work_date + v_p.start_time;
    v_end   := v_p.work_date + v_p.end_time;
    IF EXISTS (SELECT 1 FROM thefad.daily_time_record t WHERE t.permit_id = v_p.permit_id) THEN
        RAISE EXCEPTION 'You already started this overtime.';
    END IF;
    IF EXISTS (SELECT 1 FROM thefad.daily_time_record t
                WHERE t.user_id = p_user_id AND t.shift_type = 'Regular' AND t.time_out IS NULL) THEN
        RAISE EXCEPTION 'Clock out of your regular shift first.';
    END IF;
    IF v_now < v_start THEN
        RAISE EXCEPTION 'Your overtime starts at %.', to_char(v_start, 'HH12:MI AM');
    END IF;
    IF v_now >= v_end THEN
        RAISE EXCEPTION 'Your overtime window has ended.';
    END IF;
    INSERT INTO thefad.daily_time_record (user_id, time_in, status, shift_type, permit_id)
    VALUES (p_user_id, v_now,
            CASE WHEN v_now > v_start + make_interval(mins => v_p.grace_minutes) THEN 'Late' ELSE 'Present' END,
            'Overtime', v_p.permit_id)
    RETURNING dtr_id INTO p_dtr_id;
END;
$$;


--

CREATE PROCEDURE thefad.sp_overtime_out(IN p_user_id integer, INOUT p_dtr_id integer)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    PERFORM fn_close_expired_shifts();
    SELECT dtr_id INTO p_dtr_id FROM daily_time_record WHERE user_id=p_user_id AND shift_type='Overtime'
      AND time_in::date=CURRENT_DATE AND time_out IS NOT NULL ORDER BY dtr_id DESC LIMIT 1;
    IF p_dtr_id IS NULL THEN RAISE EXCEPTION 'Overtime closes automatically at its approved end.'; END IF;
END;
$$;


--

CREATE PROCEDURE thefad.sp_process_refund(IN p_user_id integer, IN p_sale_id integer, IN p_item_id integer, IN p_quantity integer, IN p_reason text, IN p_method character varying, INOUT p_refund_id integer)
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


--

CREATE PROCEDURE thefad.sp_remove_product_photo(IN p_product_id integer, IN p_image_id integer, IN p_apply_all boolean)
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


--

CREATE PROCEDURE thefad.sp_save_shift(IN p_dtr_id integer, IN p_user_id integer, IN p_time_in timestamp without time zone, IN p_time_out timestamp without time zone, IN p_note character varying, IN p_shift_start time without time zone, IN p_grace_minutes integer, IN p_shift_hours numeric, IN p_max_hours numeric, INOUT p_result_id integer)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_status VARCHAR := 'Present';
    v_hours  NUMERIC;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM thefad.users WHERE user_id = p_user_id) THEN
        RAISE EXCEPTION 'Choose a staff member.';
    END IF;
    IF p_time_in IS NULL OR p_time_out IS NULL THEN
        RAISE EXCEPTION 'Enter both the time in and the time out.';
    END IF;
    IF p_time_out <= p_time_in THEN
        RAISE EXCEPTION 'The time out must be after the time in.';
    END IF;
    IF p_time_out > LOCALTIMESTAMP THEN
        RAISE EXCEPTION 'The time out cannot be in the future.';
    END IF;
    v_hours := round(EXTRACT(EPOCH FROM (p_time_out - p_time_in)) / 3600.0, 2);
    IF v_hours > p_max_hours THEN
        RAISE EXCEPTION 'A shift cannot be longer than % hours.', p_max_hours;
    END IF;
    IF length(trim(COALESCE(p_note, ''))) < 3 THEN
        RAISE EXCEPTION 'Add a short reason.';
    END IF;
    IF EXISTS (SELECT 1 FROM thefad.daily_time_record t
                WHERE t.user_id = p_user_id AND t.shift_type = 'Regular' AND t.time_in::date = p_time_in::date
                  AND t.dtr_id IS DISTINCT FROM p_dtr_id) THEN
        RAISE EXCEPTION 'That person already has a shift on this date. Edit it instead.';
    END IF;
    IF p_time_in::time > p_shift_start + make_interval(mins => p_grace_minutes) THEN
        v_status := 'Late';
    END IF;

    IF p_dtr_id IS NULL THEN
        INSERT INTO thefad.daily_time_record (user_id, time_in, time_out, total_hours, status, note)
        VALUES (p_user_id, p_time_in, p_time_out, LEAST(v_hours, p_shift_hours), v_status, trim(p_note))
        RETURNING dtr_id INTO p_result_id;
    ELSE
        UPDATE thefad.daily_time_record
           SET user_id = p_user_id, time_in = p_time_in, time_out = p_time_out,
               total_hours = LEAST(v_hours, p_shift_hours), status = v_status, note = trim(p_note)
         WHERE dtr_id = p_dtr_id AND shift_type = 'Regular'
        RETURNING dtr_id INTO p_result_id;
        IF p_result_id IS NULL THEN
            RAISE EXCEPTION 'Shift not found.';
        END IF;
    END IF;
END;
$$;


--

CREATE PROCEDURE thefad.sp_save_shift_setting(IN p_shift_start time without time zone, IN p_shift_end time without time zone, IN p_grace_minutes integer, IN p_work_days character varying DEFAULT '1,2,3,4,5,6'::character varying)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_days VARCHAR;
BEGIN
    IF p_shift_start IS NULL OR p_shift_end IS NULL THEN
        RAISE EXCEPTION 'Enter the shift time in and time out.';
    END IF;
    IF p_shift_end <= p_shift_start THEN
        RAISE EXCEPTION 'The time out must be after the time in.';
    END IF;
    IF EXTRACT(EPOCH FROM (p_shift_end - p_shift_start)) / 3600.0 NOT BETWEEN 1 AND 12 THEN
        RAISE EXCEPTION 'A shift must be between 1 and 12 hours long.';
    END IF;
    IF p_grace_minutes IS NULL OR p_grace_minutes NOT BETWEEN 0 AND 120 THEN
        RAISE EXCEPTION 'Grace period must be between 0 and 120 minutes.';
    END IF;
    SELECT string_agg(DISTINCT d::text, ',' ORDER BY d::text) INTO v_days
      FROM unnest(string_to_array(COALESCE(p_work_days, ''), ',')) AS raw(val)
      JOIN LATERAL (SELECT trim(raw.val) AS t) s ON TRUE
      JOIN LATERAL (SELECT s.t::int AS d) p ON s.t ~ '^[1-7]$';
    IF v_days IS NULL OR length(v_days) = 0 THEN
        RAISE EXCEPTION 'Select at least one active workday.';
    END IF;
    INSERT INTO thefad.shift_setting (setting_id, shift_start, shift_end, grace_minutes, work_days, updated_at)
    VALUES (1, p_shift_start, p_shift_end, p_grace_minutes, v_days, LOCALTIMESTAMP(0))
    ON CONFLICT (setting_id) DO UPDATE
       SET shift_start = EXCLUDED.shift_start, shift_end = EXCLUDED.shift_end,
           grace_minutes = EXCLUDED.grace_minutes, work_days = EXCLUDED.work_days,
           updated_at = EXCLUDED.updated_at;
END;
$$;


--

CREATE PROCEDURE thefad.sp_set_cover_photo(IN p_product_id integer, IN p_image_id integer, IN p_apply_all boolean)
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


--

CREATE PROCEDURE thefad.sp_set_management_pin(IN p_user_id integer, IN p_password text, IN p_pin text)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $_$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM fn_login_user((SELECT username FROM users WHERE user_id=p_user_id), p_password) WHERE user_type='AD') THEN RAISE EXCEPTION 'Verify your admin password.'; END IF;
    IF p_pin IS NULL OR p_pin !~ '^[0-9]{6,12}$' THEN RAISE EXCEPTION 'Use a PIN of 6 to 12 digits.'; END IF;
    INSERT INTO management_pin(user_id,pin_hash) VALUES(p_user_id,crypt(p_pin,gen_salt('bf')))
    ON CONFLICT(user_id) DO UPDATE SET pin_hash=EXCLUDED.pin_hash, failed_attempts=0, locked_until=NULL;
    INSERT INTO change_audit(actor,entity,action) SELECT username,'management_pin','SET_PIN' FROM users WHERE user_id=p_user_id;
END;
$_$;


--

CREATE PROCEDURE thefad.sp_set_product_active(IN p_product_id integer, IN p_active boolean)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    UPDATE thefad.product SET is_active = p_active WHERE product_id = p_product_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Product not found.'; END IF;
END;
$$;


---

CREATE PROCEDURE thefad.sp_set_product_group_active(IN p_product_id integer, IN p_active boolean)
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


--

CREATE PROCEDURE thefad.sp_set_staff_active(IN p_user_id integer, IN p_active boolean)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_type   VARCHAR;
    v_active BOOLEAN;
BEGIN
    SELECT u.user_type, u.is_active INTO v_type, v_active FROM thefad.users u WHERE u.user_id = p_user_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Staff account not found.'; END IF;

    IF NOT p_active AND v_type = 'AD' AND v_active
       AND NOT EXISTS (SELECT 1 FROM thefad.users x
                        WHERE x.user_type = 'AD' AND x.is_active AND x.user_id <> p_user_id) THEN
        RAISE EXCEPTION 'At least one active admin is required.';
    END IF;

    UPDATE thefad.users SET is_active = p_active WHERE user_id = p_user_id;
END;
$$;


--

CREATE PROCEDURE thefad.sp_stock_in(IN p_user_id integer, IN p_product_id integer, IN p_quantity integer, INOUT p_balance integer)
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


--

CREATE PROCEDURE thefad.sp_stock_out(IN p_user_id integer, IN p_product_id integer, IN p_quantity integer, INOUT p_balance integer)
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


--

CREATE PROCEDURE thefad.sp_update_category(IN p_category_id integer, IN p_category_name character varying, IN p_display_order integer)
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


--

CREATE PROCEDURE thefad.sp_update_discount(IN p_discount_id integer, IN p_name character varying, IN p_percent integer, IN p_start date, IN p_end date, IN p_end_now boolean, INOUT p_updated integer)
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


--

CREATE PROCEDURE thefad.sp_update_order_status(IN p_user_id integer, IN p_sale_id integer, IN p_new_status character varying, IN p_rider_service character varying, IN p_rider_contact character varying)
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


--

CREATE PROCEDURE thefad.sp_update_overtime(IN p_permit_id integer, IN p_start time without time zone, IN p_end time without time zone, IN p_grace_minutes integer, IN p_note character varying)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE v_p overtime_permit%ROWTYPE;
BEGIN
    SELECT * INTO v_p FROM overtime_permit WHERE permit_id=p_permit_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Overtime not found.'; END IF;
    IF v_p.cancelled_at IS NOT NULL THEN RAISE EXCEPTION 'This overtime was cancelled. Allow it again to restore it.'; END IF;
    IF p_start IS NULL OR p_end IS NULL OR p_end <= p_start OR p_end - p_start > INTERVAL '8 hours' THEN RAISE EXCEPTION 'Choose an overtime window of up to 8 hours.'; END IF;
    IF COALESCE(p_grace_minutes,0) NOT BETWEEN 0 AND 120 THEN RAISE EXCEPTION 'Grace must be 0–120 minutes.'; END IF;
    IF EXISTS(SELECT 1 FROM daily_time_record WHERE permit_id=p_permit_id) THEN
        IF v_p.work_date + v_p.end_time <= LOCALTIMESTAMP OR p_start <> v_p.start_time OR p_end <= v_p.end_time OR length(trim(COALESCE(p_note,''))) < 3
           OR EXISTS(SELECT 1 FROM daily_time_record WHERE permit_id=p_permit_id AND time_out IS NOT NULL) THEN
            RAISE EXCEPTION 'Running overtime can only be extended before it ends, with the same start and a reason.';
        END IF;
    END IF;
    UPDATE overtime_permit SET start_time=p_start, end_time=p_end, grace_minutes=COALESCE(p_grace_minutes,grace_minutes), note=NULLIF(trim(p_note),'') WHERE permit_id=p_permit_id;
    UPDATE daily_time_record SET scheduled_end=v_p.work_date + p_end WHERE permit_id=p_permit_id AND time_out IS NULL;
END;
$$;


--

CREATE PROCEDURE thefad.sp_update_product(IN p_product_id integer, IN p_product_name character varying, IN p_base_price numeric, IN p_category_id integer, IN p_size character varying, IN p_color character varying, IN p_description text, IN p_apply_all boolean)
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


--

CREATE PROCEDURE thefad.sp_update_staff(IN p_user_id integer, IN p_first_name character varying, IN p_middle_name character varying, IN p_last_name character varying, IN p_user_type character varying, IN p_email character varying, IN p_station character varying, IN p_hired_on date)
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
DECLARE
    v_type   VARCHAR;
    v_active BOOLEAN;
BEGIN
    IF p_first_name IS NULL OR length(trim(p_first_name)) = 0
       OR p_last_name IS NULL OR length(trim(p_last_name)) = 0 THEN
        RAISE EXCEPTION 'First and last name are required.';
    END IF;
    IF p_user_type NOT IN ('CA', 'AD') THEN
        RAISE EXCEPTION 'Role must be Cashier or Admin.';
    END IF;
    IF p_email IS NULL OR position('@' IN p_email) = 0 THEN
        RAISE EXCEPTION 'Enter a valid email address.';
    END IF;
    IF p_hired_on > CURRENT_DATE THEN
        RAISE EXCEPTION 'The start date cannot be in the future.';
    END IF;

    SELECT u.user_type, u.is_active INTO v_type, v_active FROM thefad.users u WHERE u.user_id = p_user_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Staff account not found.'; END IF;

    IF v_type = 'AD' AND v_active AND p_user_type <> 'AD'
       AND NOT EXISTS (SELECT 1 FROM thefad.users x
                        WHERE x.user_type = 'AD' AND x.is_active AND x.user_id <> p_user_id) THEN
        RAISE EXCEPTION 'At least one active admin is required.';
    END IF;

    UPDATE thefad.users
       SET first_name = trim(p_first_name), middle_name = NULLIF(trim(p_middle_name), ''),
           last_name = trim(p_last_name), user_type = p_user_type,
           email = trim(p_email), station = NULLIF(trim(p_station), ''), hired_on = COALESCE(p_hired_on, hired_on)
     WHERE user_id = p_user_id;
EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'That email is already in use.';
END;
$$;


--


-- ------------------------------------------------------------------------
-- STEP 10: Triggers (audit trail)
-- ------------------------------------------------------------------------

CREATE TRIGGER attendance_guard BEFORE INSERT ON thefad.daily_time_record FOR EACH ROW EXECUTE FUNCTION thefad.fn_overtime_guard();

CREATE TRIGGER attendance_window BEFORE INSERT ON thefad.daily_time_record FOR EACH ROW EXECUTE FUNCTION thefad.fn_attendance_window();

CREATE TRIGGER audit_identity BEFORE INSERT ON thefad.change_audit FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_identity();

CREATE TRIGGER permit_window_guard BEFORE INSERT OR UPDATE ON thefad.overtime_permit FOR EACH ROW EXECUTE FUNCTION thefad.fn_permit_window_guard();

CREATE TRIGGER protect_audit BEFORE DELETE OR UPDATE OR TRUNCATE ON thefad.change_audit FOR EACH STATEMENT EXECUTE FUNCTION thefad.fn_reject_audit_mutation();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.category FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.daily_time_record FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.discount FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.inventory_logs FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.overtime_permit FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.product FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.product_image FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.product_photo FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.refund FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.sale_item FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.sales FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.shift_setting FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();

CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.users FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();


-- ------------------------------------------------------------------------
-- STEP 11: Login function permissions (as in the original 01_auth.sql)
-- ------------------------------------------------------------------------

-- fn_login_user is SECURITY DEFINER (it reads password_hash for the app).
-- Only the database owner may run it until you grant it to an app role.
REVOKE ALL ON FUNCTION thefad.fn_login_user(character varying, text) FROM PUBLIC;
-- Later, when you create an app login role (the original scripts call it fad_app):
-- GRANT EXECUTE ON FUNCTION thefad.fn_login_user(character varying, text) TO fad_app;


-- ------------------------------------------------------------------------
-- STEP 12: Required starting data: the single shift-settings row
-- ------------------------------------------------------------------------

-- fn_get_shift_setting and the clock-in/out screens read row setting_id = 1.
-- Defaults are 09:00 to 17:00 with a 15-minute grace period; change them later
-- with:  CALL thefad.sp_save_shift_setting('08:00', '17:00', 10);
INSERT INTO thefad.shift_setting (setting_id) VALUES (1)
ON CONFLICT (setting_id) DO NOTHING;


-- ------------------------------------------------------------------------
-- STEP 13: OPTIONAL: create your first admin account
-- ------------------------------------------------------------------------

-- A new database has no users, so nobody can log in yet.
-- 1) Change the username, names, email and ESPECIALLY the password below.
-- 2) Remove the two leading dashes from the lines that start with "-- CALL"
--    and "--      " (the whole statement), then run it.
-- (Role 'AD' = admin, 'CA' = cashier.)
--
-- CALL thefad.sp_create_staff(
--     'myadmin',               -- username (3+ characters)
--     'ChangeThisPassword1!',  -- password (8+ characters)  <-- CHANGE THIS
--     'First', NULL, 'Last',   -- first / middle (optional) / last name
--     'AD',                    -- role
--     'you@example.com',       -- email
--     NULL,                    -- station (optional)
--     CURRENT_DATE,            -- hired on
--     NULL                     -- (output: new user id)
-- );
