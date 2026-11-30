-- =====================================================================
--  THE FAD DATABASE  -  OPTIONAL ROLES AND PERMISSIONS
--  Copied from the original dump. You do NOT need this to run the system
--  if your app connects as the database owner (for example "postgres").
--
--  Run this only AFTER thefad_setup.sql. Edit the passwords first.
--  The original dump also granted a role named "thefad"; that grant is
--  included at the end.
-- =====================================================================

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'admin_role')   THEN CREATE ROLE admin_role;   END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'cashier_role') THEN CREATE ROLE cashier_role; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'thefad')       THEN CREATE ROLE thefad LOGIN PASSWORD 'CHANGE_ME'; END IF;
END $$;

GRANT USAGE ON SCHEMA thefad TO cashier_role;
GRANT USAGE ON SCHEMA thefad TO admin_role;

REVOKE ALL ON FUNCTION thefad.fn_login_user(p_username character varying, p_password text) FROM PUBLIC;

REVOKE ALL ON FUNCTION thefad.fn_refund_report(p_start_date date, p_end_date date) FROM PUBLIC;
GRANT ALL ON FUNCTION thefad.fn_refund_report(p_start_date date, p_end_date date) TO thefad;

REVOKE ALL ON PROCEDURE thefad.sp_create_discount(IN p_discount_name character varying, IN p_discount_percentage integer, IN p_start_date date, IN p_end_date date, IN p_scope character varying, IN p_product_id integer, INOUT p_discount_id integer) FROM PUBLIC;
GRANT ALL ON PROCEDURE thefad.sp_create_discount(IN p_discount_name character varying, IN p_discount_percentage integer, IN p_start_date date, IN p_end_date date, IN p_scope character varying, IN p_product_id integer, INOUT p_discount_id integer) TO thefad;

REVOKE ALL ON PROCEDURE thefad.sp_update_discount(IN p_discount_id integer, IN p_discount_name character varying, IN p_discount_percentage integer, IN p_start_date date, IN p_end_date date, IN p_end_now boolean, INOUT p_products_updated integer) FROM PUBLIC;
GRANT ALL ON PROCEDURE thefad.sp_update_discount(IN p_discount_id integer, IN p_discount_name character varying, IN p_discount_percentage integer, IN p_start_date date, IN p_end_date date, IN p_end_now boolean, INOUT p_products_updated integer) TO thefad;

GRANT ALL ON TABLE thefad.category TO admin_role;
GRANT SELECT ON TABLE thefad.category TO cashier_role;

GRANT ALL ON TABLE thefad.daily_time_record TO admin_role;
GRANT SELECT,INSERT ON TABLE thefad.daily_time_record TO cashier_role;

GRANT UPDATE(time_out) ON TABLE thefad.daily_time_record TO cashier_role;

GRANT UPDATE(total_hours) ON TABLE thefad.daily_time_record TO cashier_role;

GRANT ALL ON TABLE thefad.discount TO admin_role;
GRANT SELECT ON TABLE thefad.discount TO cashier_role;

GRANT ALL ON TABLE thefad.inventory_logs TO admin_role;
GRANT SELECT,INSERT ON TABLE thefad.inventory_logs TO cashier_role;

GRANT ALL ON TABLE thefad.product TO admin_role;
GRANT SELECT ON TABLE thefad.product TO cashier_role;

GRANT UPDATE(current_stock) ON TABLE thefad.product TO cashier_role;

GRANT ALL ON TABLE thefad.refund TO admin_role;
GRANT SELECT,INSERT ON TABLE thefad.refund TO cashier_role;

GRANT ALL ON TABLE thefad.sale_item TO admin_role;
GRANT SELECT,INSERT,UPDATE ON TABLE thefad.sale_item TO cashier_role;

GRANT ALL ON TABLE thefad.sales TO admin_role;
GRANT SELECT,INSERT,UPDATE ON TABLE thefad.sales TO cashier_role;


GRANT ALL ON TABLE thefad.users TO admin_role;

GRANT SELECT(user_id) ON TABLE thefad.users TO cashier_role;

GRANT SELECT(username) ON TABLE thefad.users TO cashier_role;

GRANT SELECT(first_name) ON TABLE thefad.users TO cashier_role;

GRANT SELECT(last_name) ON TABLE thefad.users TO cashier_role;

GRANT SELECT(user_type) ON TABLE thefad.users TO cashier_role;

GRANT SELECT(station) ON TABLE thefad.users TO cashier_role;

GRANT SELECT(email) ON TABLE thefad.users TO cashier_role;
