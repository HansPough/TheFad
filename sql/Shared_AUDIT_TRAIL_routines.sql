-- =====================================================================
--  THE FAD DATABASE  -  STORED ROUTINES
--  Assigned to : Whole group (shared)
--  Table(s)    : CHANGE_AUDIT (system table, not assigned to one member)
-- =====================================================================
--
--  Run AFTER thefad_setup.sql (the tables must already exist).
--  Safe to run again: routines use CREATE OR REPLACE.
--
--  NOTE: The triggers that call these functions (record_change on 13 tables,
--        protect_audit, audit_identity) are included at the bottom of this
--        file.
--

-- =====================================================================
--  PREPARE (only matters on an older database; safe to repeat)
-- =====================================================================
ALTER TABLE thefad.change_audit ADD COLUMN IF NOT EXISTS actor_name TEXT, ADD COLUMN IF NOT EXISTS actor_role TEXT;

-- =====================================================================
--  MAIN ROUTINES
-- =====================================================================

-- ---------------------------------------------------------------------
-- fn_audit_change   [main]
-- Trigger function that writes a row to change_audit for every insert,
-- update or delete on the audited tables (13 tables, see Part C).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_audit_change(
) RETURNS trigger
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

-- ---------------------------------------------------------------------
-- fn_reject_audit_mutation   [main]
-- Trigger function that makes the audit trail append-only: any attempt to
-- update, delete or truncate change_audit raises "Audit history cannot be
-- edited or deleted."
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_reject_audit_mutation(
) RETURNS trigger
    LANGUAGE plpgsql
    AS $$ BEGIN RAISE EXCEPTION 'Audit history cannot be edited or deleted.'; END $$;

-- ---------------------------------------------------------------------
-- fn_audit_logs   [main]
-- Searchable, paged view of the audit trail (change_audit). Filters by date
-- range, actor name (partial match), table name and action. Newest first.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_audit_logs(
    p_start date,
    p_end date,
    p_actor text,
    p_entity text,
    p_action text,
    p_offset integer
) RETURNS SETOF thefad.change_audit
    LANGUAGE sql STABLE
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
    SELECT * FROM change_audit WHERE occurred_at >= p_start AND occurred_at < p_end + 1
      AND (p_actor IS NULL OR actor ILIKE '%' || p_actor || '%')
      AND (p_entity IS NULL OR entity = p_entity) AND (p_action IS NULL OR action = p_action)
    ORDER BY occurred_at DESC, audit_id DESC LIMIT 51 OFFSET GREATEST(0, p_offset);
$$;

-- ---------------------------------------------------------------------
-- fn_search_audit_logs   [supporting]
-- Same paged view as fn_audit_logs, plus a free-text search on the staff
-- name or username. p_actor is kept for signature compatibility; the UI
-- passes NULL and folds the old username box into p_search.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_search_audit_logs(
    p_start date,
    p_end date,
    p_actor text,
    p_entity text,
    p_action text,
    p_search text,
    p_offset integer
) RETURNS SETOF thefad.change_audit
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

-- ---------------------------------------------------------------------
-- fn_audit_identity   [main]
-- Trigger function (before insert on change_audit). Looks up the actor's
-- username in users and stores their full name and role on the audit row.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_audit_identity(
) RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'thefad', 'public', 'pg_temp'
    AS $$
BEGIN
    SELECT concat_ws(' ', first_name, last_name), user_type INTO NEW.actor_name, NEW.actor_role
    FROM users WHERE username=NEW.actor;
    RETURN NEW;
END;
$$;

-- ---------------------------------------------------------------------
-- fn_audit_snapshot   [main]
-- Helper used by fn_audit_change. Takes a row as JSON and removes every key
-- whose name contains password, passwd, pin, secret or token, plus
-- image_data, so credentials and photos never reach the audit log. Read-
-- only and immutable.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_audit_snapshot(
    p_row jsonb
) RETURNS jsonb
    LANGUAGE sql IMMUTABLE
    AS $$
    SELECT COALESCE(jsonb_object_agg(key, value), '{}'::jsonb)
    FROM jsonb_each(p_row)
    WHERE key !~* '(password|passwd|pin|secret|token|image_data)';
$$;

-- =====================================================================
--  TRIGGERS that use the routines above (dropped and re-created)
-- =====================================================================

DROP TRIGGER IF EXISTS audit_identity ON thefad.change_audit;
CREATE TRIGGER audit_identity BEFORE INSERT ON thefad.change_audit FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_identity();
DROP TRIGGER IF EXISTS protect_audit ON thefad.change_audit;
CREATE TRIGGER protect_audit BEFORE DELETE OR UPDATE OR TRUNCATE ON thefad.change_audit FOR EACH STATEMENT EXECUTE FUNCTION thefad.fn_reject_audit_mutation();
DROP TRIGGER IF EXISTS record_change ON thefad.category;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.category FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.daily_time_record;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.daily_time_record FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.discount;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.discount FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.inventory_logs;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.inventory_logs FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.overtime_permit;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.overtime_permit FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.product;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.product FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.product_image;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.product_image FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.product_photo;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.product_photo FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.refund;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.refund FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.sale_item;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.sale_item FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.sales;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.sales FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.shift_setting;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.shift_setting FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
DROP TRIGGER IF EXISTS record_change ON thefad.users;
CREATE TRIGGER record_change AFTER INSERT OR DELETE OR UPDATE ON thefad.users FOR EACH ROW EXECUTE FUNCTION thefad.fn_audit_change();
