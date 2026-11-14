-- t65_punishment: withholding_increment without increments_withheld fails (23514);
-- dismissal without a charge sheet fails (23514); severity is 'minor' for censure; a
-- charge sheet decided 'punished' without a punishment fails once the deferred check
-- runs (SET CONSTRAINTS ALL IMMEDIATE inside the test, 23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't65_punishment';

DO $$
DECLARE
  v_sa       uuid;
  v_maker    uuid;
  v_role     uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_emp      uuid;
  v_cs       uuid;
  v_severity text;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't65_punishment failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T65-HO', 'T65 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T65-DV', 'T65 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t65_maker', 'T65 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'disciplinary_cases', r.resource_code = 'disciplinary_cases',
         r.resource_code = 'disciplinary_cases'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'disciplinary_cases');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t65_maker', 'T65 Maker', '$argon2id$t65') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T65-1', '6501', '1985-01-01', 'ssc', 'male', '2010-01-01', v_div) RETURNING id INTO v_emp;

  PERFORM set_config('app.user_id', v_maker::text, true);

  -- withholding_increment without increments_withheld.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.punishments (order_date, employee_id, punishment_kind, effective_from)
    VALUES ('2026-04-01', v_emp, 'withholding_increment', '2026-04-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't65_punishment failed: withholding_increment without increments_withheld was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't65_punishment failed: withholding_increment expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- dismissal (major) without a charge sheet.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.punishments (order_date, employee_id, punishment_kind, effective_from)
    VALUES ('2026-04-01', v_emp, 'dismissal', '2026-04-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't65_punishment failed: a dismissal without a charge sheet was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't65_punishment failed: dismissal without a charge sheet expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- censure is minor.
  INSERT INTO hr.punishments (order_date, employee_id, punishment_kind, effective_from)
  VALUES ('2026-04-01', v_emp, 'censure', '2026-04-01') RETURNING severity INTO v_severity;
  IF v_severity IS DISTINCT FROM 'minor' THEN
    RAISE EXCEPTION 't65_punishment failed: censure severity is %, expected minor', v_severity;
  END IF;

  -- 'punished' decision without any punishment for that sheet.
  INSERT INTO hr.charge_sheets (order_date, employee_id, allegations, source)
  VALUES ('2026-02-01', v_emp, 'T65 allegation', 'complaint') RETURNING id INTO v_cs;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.charge_sheets SET status = 'issued' WHERE id = v_cs;
  UPDATE hr.charge_sheets
     SET status = 'decided', decision = 'punished', decision_on = '2026-04-01', decision_order_no = 'T65-DEC-1'
   WHERE id = v_cs;          -- accepted for now: the check is deferred

  v_state := NULL;
  BEGIN
    SET CONSTRAINTS ALL IMMEDIATE;   -- runs the deferred check now
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't65_punishment failed: a punished decision without a punishment passed the deferred check';
  ELSIF v_state <> '23514' OR position('punish' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't65_punishment failed: deferred check expected 23514 about the punishment, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't65_punishment failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't65_punishment failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t65_punishment
