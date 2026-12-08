-- =====================================================================
--  THE FAD DATABASE  -  STORED ROUTINES
--  Assigned to : Marc Romher Decembrano
--  Table(s)    : USERS, DAILY_TIME_RECORD
-- =====================================================================
--
--  Run AFTER thefad_setup.sql (the tables must already exist).
--  Safe to run again: routines use CREATE OR REPLACE.
--
--  OPERATION MAP (what each CRUD operation calls)
--  -------------------------------------------------------------------
--  [READ] USERS: View Staff Directory  ->  fn_list_staff (and fn_get_staff
--      for one person)
--  [UPDATE] USERS: Update Staff Profile and Role Assignment  ->
--      sp_update_staff  (no hourly rate)
--  [UPDATE] USERS: Set Management PIN (admin)  ->  sp_set_management_pin,
--      fn_verify_management_pin
--  [UPDATE] USERS: Deactivate Staff Account  ->  sp_set_staff_active
--  [CREATE] DAILY_TIME_RECORD: Clock In  ->  sp_clock_in  (checks
--      fn_staff_access: Mon-Sat, inside the shift, once a day)
--  [UPDATE] DAILY_TIME_RECORD: Clock Out (automatic at the scheduled end)  ->
--      sp_clock_out (returns the auto-closed record), fn_close_expired_shifts
--  [READ] DAILY_TIME_RECORD: View Attendance Records  ->  fn_my_attendance
--      (own), fn_attendance_board (admin)
--  [CREATE/UPDATE] DAILY_TIME_RECORD: Add / Correct a Shift (replaces "delete
--      erroneous record")  ->  sp_save_shift, fn_get_shift
--
--  NOTE: Payroll Summary was dropped (no fn_payroll, no hourly_rate).
--  NOTE: Clock Out is automatic now: shifts close by themselves at the
--        scheduled end (fn_close_expired_shifts). sp_clock_out only returns
--        the closed record, and refuses a manual time-out.
--  NOTE: sp_clock_in works Monday to Saturday, inside the shift window from
--        shift_setting, once per day. Shift times come from shift_setting,
--        so the caller only sends the user.
--  NOTE: No delete routine for attendance records, by decision: corrections
--        go through sp_save_shift.
--  NOTE: sp_create_staff and fn_login_user are Sign Up / Sign In, which the
--        sprint excludes; they are included only because the system needs
--        them.
--

-- =====================================================================
--  PREPARE (only matters on an older database; safe to repeat)
-- =====================================================================
ALTER TABLE thefad.daily_time_record ADD COLUMN IF NOT EXISTS scheduled_end TIMESTAMP;
ALTER TABLE thefad.overtime_permit ADD COLUMN IF NOT EXISTS cancelled_at TIMESTAMP;
CREATE INDEX IF NOT EXISTS attendance_due ON thefad.daily_time_record (scheduled_end) WHERE time_out IS NULL;
-- (An older database with attendance data also needs scheduled_end filled in for existing rows;
--  the group's 05_attendance_audit.sql does that.)

-- =====================================================================
--  MAIN ROUTINES
-- =====================================================================

-- ---------------------------------------------------------------------
-- fn_list_staff   [main]
-- Lists all staff, active ones first, with a clocked_in flag (true when the
-- person has an open time record).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_list_staff(
) RETURNS TABLE(
    user_id integer,
    username character varying,
    first_name character varying,
    last_name character varying,
    user_type character varying,
    email character varying,
    station character varying,
    is_active boolean,
    clocked_in boolean,
    hired_on date
)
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

-- ---------------------------------------------------------------------
-- sp_update_staff   [main]
-- Edits a staff member's name, role, email, station and hire date, with the
-- same validations as sp_create_staff. Will not demote the last active
-- admin.
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS thefad.sp_update_staff(integer, character varying, character varying, character varying, character varying, character varying, date);
CREATE OR REPLACE PROCEDURE thefad.sp_update_staff(
    IN p_user_id integer,
    IN p_first_name character varying,
    IN p_middle_name character varying,
    IN p_last_name character varying,
    IN p_user_type character varying,
    IN p_email character varying,
    IN p_station character varying,
    IN p_hired_on date
)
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

-- ---------------------------------------------------------------------
-- sp_set_management_pin   [main]
-- Sets or resets an admin's management PIN.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_set_management_pin(
    IN p_user_id integer,
    IN p_password text,
    IN p_pin text
)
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

-- ---------------------------------------------------------------------
-- sp_set_staff_active   [main]
-- Activates or deactivates a staff account. The last active admin cannot be
-- deactivated.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_set_staff_active(
    IN p_user_id integer,
    IN p_active boolean
)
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

-- ---------------------------------------------------------------------
-- sp_clock_in   [main]
-- Staff clock-in for the regular shift. Returns the new time-record ID.
-- Shift times come from shift_setting, so the caller only sends the user.
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS thefad.sp_clock_in(integer, time without time zone, integer, numeric, integer);
CREATE OR REPLACE PROCEDURE thefad.sp_clock_in(
    IN p_user_id integer,
    INOUT p_dtr_id integer
)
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

-- ---------------------------------------------------------------------
-- sp_clock_out   [main]
-- Does not clock anyone out by hand any more. Shifts close by themselves at
-- the scheduled end. This procedure runs that clean-up
-- (fn_close_expired_shifts) and returns the ID of today's closed regular
-- record.
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS thefad.sp_clock_out(integer, numeric, numeric, timestamp without time zone, integer);
CREATE OR REPLACE PROCEDURE thefad.sp_clock_out(
    IN p_user_id integer,
    IN p_time_out timestamp without time zone,
    INOUT p_dtr_id integer
)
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

-- ---------------------------------------------------------------------
-- fn_my_attendance   [main]
-- A single user's own recent time records (limit supplied by the caller),
-- newest first.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_my_attendance(
    p_user_id integer,
    p_limit integer
) RETURNS TABLE(
    dtr_id integer,
    shift_type character varying,
    time_in timestamp without time zone,
    time_out timestamp without time zone,
    total_hours numeric,
    overtime_hours numeric,
    status character varying,
    note character varying
)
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

-- ---------------------------------------------------------------------
-- fn_attendance_board   [main]
-- Attendance board for a date range. Combines real time records with
-- generated rows for missing days.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_attendance_board(
    p_start date,
    p_end date,
    p_user_id integer,
    p_work_days text
) RETURNS TABLE(
    dtr_id integer,
    user_id integer,
    full_name text,
    work_day date,
    shift_type text,
    time_in timestamp without time zone,
    time_out timestamp without time zone,
    total_hours numeric,
    overtime_hours numeric,
    status text,
    note character varying
)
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

-- ---------------------------------------------------------------------
-- sp_save_shift   [main]
-- Admin tool to add or correct a regular shift by hand. A NULL dtr_id
-- inserts a new record; otherwise it updates the existing one. Returns the
-- record ID.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_save_shift(
    IN p_dtr_id integer,
    IN p_user_id integer,
    IN p_time_in timestamp without time zone,
    IN p_time_out timestamp without time zone,
    IN p_note character varying,
    IN p_shift_start time without time zone,
    IN p_grace_minutes integer,
    IN p_shift_hours numeric,
    IN p_max_hours numeric,
    INOUT p_result_id integer
)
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

-- =====================================================================
--  SUPPORTING ROUTINES (used by the main ones or by the app)
-- =====================================================================

-- ---------------------------------------------------------------------
-- fn_get_staff   [supporting]
-- Returns one staff account's profile. The password hash is not included.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_get_staff(
    p_user_id integer
) RETURNS TABLE(
    user_id integer,
    username character varying,
    first_name character varying,
    last_name character varying,
    user_type character varying,
    email character varying,
    station character varying,
    is_active boolean,
    hired_on date
)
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

-- ---------------------------------------------------------------------
-- fn_verify_management_pin   [supporting]
-- Checks an admin's management PIN, used for approval prompts. Finds the
-- active admin (user_type AD) by username and compares the PIN with the
-- stored bcrypt hash. Returns one row with verified = true or false.
-- Five wrong PINs lock that admin's PIN for 5 minutes.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_verify_management_pin(
    p_username text,
    p_pin text
) RETURNS TABLE(
    verified boolean
)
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

-- ---------------------------------------------------------------------
-- sp_create_staff   [supporting]
-- Creates a staff account. Returns the new user ID.
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS thefad.sp_create_staff(character varying, text, character varying, character varying, character varying, character varying, character varying, date, integer);
CREATE OR REPLACE PROCEDURE thefad.sp_create_staff(
    IN p_username character varying,
    IN p_password text,
    IN p_first_name character varying,
    IN p_middle_name character varying,
    IN p_last_name character varying,
    IN p_user_type character varying,
    IN p_email character varying,
    IN p_station character varying,
    IN p_hired_on date,
    INOUT p_user_id integer
)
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

-- ---------------------------------------------------------------------
-- fn_login_user   [supporting]
-- Checks a username and password. Returns the user's details only if the
-- account is active and the password matches its bcrypt hash (pgcrypto's
-- crypt). No row means the login failed. The hash is never returned.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_login_user(
    p_username character varying,
    p_password text
) RETURNS TABLE(
    user_id integer,
    username character varying,
    first_name character varying,
    last_name character varying,
    user_type character varying
)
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

-- ---------------------------------------------------------------------
-- fn_get_shift   [supporting]
-- Returns one regular shift record with the employee's name, for the edit-
-- shift screen.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_get_shift(
    p_dtr_id integer
) RETURNS TABLE(
    dtr_id integer,
    user_id integer,
    full_name text,
    time_in timestamp without time zone,
    time_out timestamp without time zone,
    status character varying,
    note character varying
)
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

-- ---------------------------------------------------------------------
-- fn_get_shift_setting   [supporting]
-- Returns the store-wide shift settings (start, end, grace minutes) and the
-- calculated shift length in hours. There is only ever one settings row
-- (setting_id = 1).
-- ---------------------------------------------------------------------
DROP FUNCTION IF EXISTS thefad.fn_get_shift_setting();
CREATE OR REPLACE FUNCTION thefad.fn_get_shift_setting(
) RETURNS TABLE(
    shift_start time without time zone,
    shift_end time without time zone,
    grace_minutes integer,
    shift_hours numeric,
    work_days character varying
)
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

-- ---------------------------------------------------------------------
-- sp_save_shift_setting   [supporting]
-- Saves the store-wide shift start, end, grace period and active workdays.
-- The shift must be 1 to 12 hours long and grace 0 to 120 minutes.
-- Inserts or updates the single settings row (setting_id = 1).
-- ---------------------------------------------------------------------
DROP PROCEDURE IF EXISTS thefad.sp_save_shift_setting(time without time zone, time without time zone, integer);
CREATE OR REPLACE PROCEDURE thefad.sp_save_shift_setting(
    IN p_shift_start time without time zone,
    IN p_shift_end time without time zone,
    IN p_grace_minutes integer,
    IN p_work_days character varying DEFAULT '1,2,3,4,5,6'
)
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

-- ---------------------------------------------------------------------
-- sp_allow_overtime   [supporting]
-- An admin grants a staff member overtime on a given day. Returns the
-- permit ID.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_allow_overtime(
    IN p_admin_id integer,
    IN p_user_id integer,
    IN p_work_date date,
    IN p_start time without time zone,
    IN p_end time without time zone,
    IN p_grace_minutes integer,
    IN p_note character varying,
    INOUT p_permit_id integer
)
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

-- ---------------------------------------------------------------------
-- sp_update_overtime   [supporting]
-- Edits an overtime permit's window, grace period and note.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_update_overtime(
    IN p_permit_id integer,
    IN p_start time without time zone,
    IN p_end time without time zone,
    IN p_grace_minutes integer,
    IN p_note character varying
)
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

-- ---------------------------------------------------------------------
-- sp_cancel_overtime   [supporting]
-- Cancels an overtime permit (soft delete: stamps cancelled_at), unless the
-- employee has already started it. The row is kept for history.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_cancel_overtime(
    IN p_permit_id integer
)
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

-- ---------------------------------------------------------------------
-- sp_overtime_in   [supporting]
-- Staff clock-in for approved overtime. Returns the new time-record ID.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_overtime_in(
    IN p_user_id integer,
    INOUT p_dtr_id integer
)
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

-- ---------------------------------------------------------------------
-- sp_overtime_out   [supporting]
-- Does not clock anyone out by hand any more. Overtime closes automatically
-- at its approved end. This procedure runs fn_close_expired_shifts and
-- returns today's closed overtime record, or raises "Overtime closes
-- automatically at its approved end." if it is still running.
-- ---------------------------------------------------------------------
CREATE OR REPLACE PROCEDURE thefad.sp_overtime_out(
    IN p_user_id integer,
    INOUT p_dtr_id integer
)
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

-- ---------------------------------------------------------------------
-- fn_list_overtime   [supporting]
-- Lists overtime permits in a date range with a computed status.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_list_overtime(
    p_start date,
    p_end date
) RETURNS TABLE(
    permit_id integer,
    user_id integer,
    full_name text,
    work_date date,
    start_time time without time zone,
    end_time time without time zone,
    grace_minutes integer,
    note character varying,
    status text,
    hours_worked numeric
)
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

-- ---------------------------------------------------------------------
-- fn_get_overtime   [supporting]
-- Returns one overtime permit with the employee's name and a started flag
-- (true once a time record exists for it).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_get_overtime(
    p_permit_id integer
) RETURNS TABLE(
    permit_id integer,
    user_id integer,
    full_name text,
    work_date date,
    start_time time without time zone,
    end_time time without time zone,
    grace_minutes integer,
    note character varying,
    started boolean
)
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

-- ---------------------------------------------------------------------
-- fn_my_overtime   [supporting]
-- A user's upcoming overtime permits (today onward) and the matching time
-- record if they have already started.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_my_overtime(
    p_user_id integer
) RETURNS TABLE(
    permit_id integer,
    work_date date,
    start_time time without time zone,
    end_time time without time zone,
    grace_minutes integer,
    note character varying,
    dtr_id integer,
    time_in timestamp without time zone,
    time_out timestamp without time zone
)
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

-- ---------------------------------------------------------------------
-- fn_staff_access   [supporting]
-- Tells the app what a staff member may do right now. It first closes any
-- expired shifts (fn_close_expired_shifts), so it writes data. Returns one
-- row: active, allowed, can_clock_in, the current shop time, the shift end
-- and the role.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_staff_access(
    p_user_id integer
) RETURNS TABLE(
    active boolean,
    allowed boolean,
    can_clock_in boolean,
    shop_now timestamp without time zone,
    shift_end timestamp without time zone,
    user_type character varying
)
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

-- ---------------------------------------------------------------------
-- fn_close_expired_shifts   [supporting]
-- Closes every open time record whose scheduled end has passed. Sets
-- time_out to the scheduled end, works out total_hours (rounded to 2
-- decimals) and adds the note "Automatically closed at scheduled end".
-- Returns how many records were closed.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_close_expired_shifts(
) RETURNS integer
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

-- ---------------------------------------------------------------------
-- fn_attendance_window   [supporting]
-- Trigger function (before insert on daily_time_record). Fills in
-- scheduled_end when it is empty: the overtime permit's end time for
-- overtime, otherwise the shift end from shift_setting on the day of the
-- clock-in.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_attendance_window(
) RETURNS trigger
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

-- ---------------------------------------------------------------------
-- fn_overtime_guard   [supporting]
-- Trigger function (before insert on daily_time_record, named
-- attendance_guard). Protects every new time record.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_overtime_guard(
) RETURNS trigger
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

-- ---------------------------------------------------------------------
-- fn_permit_window_guard   [supporting]
-- Trigger function (before insert or update on overtime_permit). From
-- Monday to Saturday, overtime may not overlap the regular shift hours: it
-- raises "Overtime cannot overlap the regular shift."
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION thefad.fn_permit_window_guard(
) RETURNS trigger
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

-- =====================================================================
--  TRIGGERS that use the routines above (dropped and re-created)
-- =====================================================================

DROP TRIGGER IF EXISTS attendance_guard ON thefad.daily_time_record;
CREATE TRIGGER attendance_guard BEFORE INSERT ON thefad.daily_time_record FOR EACH ROW EXECUTE FUNCTION thefad.fn_overtime_guard();
DROP TRIGGER IF EXISTS attendance_window ON thefad.daily_time_record;
CREATE TRIGGER attendance_window BEFORE INSERT ON thefad.daily_time_record FOR EACH ROW EXECUTE FUNCTION thefad.fn_attendance_window();
DROP TRIGGER IF EXISTS permit_window_guard ON thefad.overtime_permit;
CREATE TRIGGER permit_window_guard BEFORE INSERT OR UPDATE ON thefad.overtime_permit FOR EACH ROW EXECUTE FUNCTION thefad.fn_permit_window_guard();
