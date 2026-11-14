-- t64_charge_sheet: inquiry officer = accused fails (23514); a valid path issued ->
-- reply_received -> under_inquiry -> decided works; 'decided' without
-- decision_order_no fails (23514); a decided sheet cannot change (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't64_charge_sheet';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_emp     uuid;
  v_officer uuid;
  v_cs1     uuid;
  v_cs2     uuid;
  v_status  text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't64_charge_sheet failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T64-HO', 'T64 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T64-DV', 'T64 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  -- Maker with create/edit/approve on disciplinary_cases and view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t64_maker', 'T64 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'disciplinary_cases', r.resource_code = 'disciplinary_cases',
         r.resource_code = 'disciplinary_cases'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'disciplinary_cases');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t64_maker', 'T64 Maker', '$argon2id$t64') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T64-1', '6401', '1985-01-01', 'ssc', 'male', '2010-01-01', v_div) RETURNING id INTO v_emp;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T64-2', '6402', '1975-01-01', 'ssc', 'female', '2000-01-01', v_div) RETURNING id INTO v_officer;

  PERFORM set_config('app.user_id', v_maker::text, true);

  -- Inquiry officer = accused.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.charge_sheets (order_date, employee_id, allegations, source, inquiry_officer_id)
    VALUES ('2026-02-01', v_emp, 'T64 allegation', 'complaint', v_emp);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't64_charge_sheet failed: the accused was accepted as inquiry officer';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't64_charge_sheet failed: inquiry officer = accused expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- Valid path.
  INSERT INTO hr.charge_sheets (order_date, employee_id, allegations, source, inquiry_officer_id)
  VALUES ('2026-02-01', v_emp, 'T64 allegation 1', 'complaint', v_officer) RETURNING id INTO v_cs1;
  INSERT INTO hr.charge_sheets (order_date, employee_id, allegations, source)
  VALUES ('2026-02-02', v_emp, 'T64 allegation 2', 'other') RETURNING id INTO v_cs2;

  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.charge_sheets SET status = 'issued' WHERE id IN (v_cs1, v_cs2);
  UPDATE hr.charge_sheets SET status = 'reply_received', reply_received_on = '2026-02-15' WHERE id = v_cs1;
  UPDATE hr.charge_sheets SET status = 'under_inquiry', inquiry_report_on = '2026-03-15' WHERE id = v_cs1;
  UPDATE hr.charge_sheets
     SET status = 'decided', decision = 'warning', decision_on = '2026-04-01', decision_order_no = 'T64-DEC-1'
   WHERE id = v_cs1;
  SELECT status INTO v_status FROM hr.charge_sheets WHERE id = v_cs1;
  IF v_status IS DISTINCT FROM 'decided' THEN
    RAISE EXCEPTION 't64_charge_sheet failed: the valid path ended in %, expected decided', v_status;
  END IF;

  -- decided without decision_order_no.
  v_state := NULL;
  BEGIN
    UPDATE hr.charge_sheets SET status = 'decided', decision = 'exonerated', decision_on = '2026-04-02'
     WHERE id = v_cs2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't64_charge_sheet failed: decided without decision_order_no was accepted';
  ELSIF v_state <> '23514' OR position('decision_order_no' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't64_charge_sheet failed: decided without order no expected 23514 naming decision_order_no, got %: %', v_state, v_msg;
  END IF;

  -- A decided sheet cannot change.
  v_state := NULL;
  BEGIN
    UPDATE hr.charge_sheets SET comments = 'T64 change after decision' WHERE id = v_cs1;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't64_charge_sheet failed: a decided charge sheet was changed';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't64_charge_sheet failed: changing a decided sheet expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't64_charge_sheet failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't64_charge_sheet failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t64_charge_sheet
