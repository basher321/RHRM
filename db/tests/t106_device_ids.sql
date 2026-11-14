-- t106_device_ids: reusing a (device_kind, enrol_id) for another employee fails (23505
-- on employee_device_ids_kind_enrol_uq); hr.import_punches resolves a known enrol ID to
-- its employee and stores an unknown one with employee_id NULL, counted as unmatched.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't106_device_ids';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_e1     uuid;
  v_e2     uuid;
  v_import uuid;
  v_imp    hr.attendance_imports%ROWTYPE;
  v_who    uuid;
  v_found  boolean;
  v_state  text;
  v_msg    text;
  v_con    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't106_device_ids failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T106-HO', 'T106 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T106-DV', 'T106 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T106-ZN', 'T106 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T106-BR', 'T106 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T106-1', '1061', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_e1;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T106-2', '1062', '1991-01-01', 'ssc', 'female', '2020-01-01', v_branch) RETURNING id INTO v_e2;

  INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
  VALUES (v_e1, 'biometric', 'T106-ENR-1', '2026-01-01');

  -- Reusing the enrol ID for another employee fails.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
    VALUES (v_e2, 'biometric', 'T106-ENR-1', '2026-06-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't106_device_ids failed: a reused enrol ID was accepted';
  ELSIF v_state <> '23505' OR v_con IS DISTINCT FROM 'employee_device_ids_kind_enrol_uq' THEN
    RAISE EXCEPTION 't106_device_ids failed: reuse expected 23505 on employee_device_ids_kind_enrol_uq, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- Import one known and one unknown enrol ID.
  v_import := hr.import_punches('t106', NULL, jsonb_build_array(
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T106-ENR-1',     'punched_at', '2026-11-10 09:00+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T106-ENR-UNKNOWN', 'punched_at', '2026-11-10 09:05+06')));
  SELECT * INTO v_imp FROM hr.attendance_imports WHERE id = v_import;
  IF v_imp.rows_total <> 2 OR v_imp.rows_inserted <> 2 OR v_imp.rows_unmatched <> 1
     OR v_imp.rows_duplicate <> 0 OR v_imp.rows_invalid <> 0 THEN
    RAISE EXCEPTION 't106_device_ids failed: import counts total % inserted % unmatched % duplicate % invalid %, expected 2/2/1/0/0',
      v_imp.rows_total, v_imp.rows_inserted, v_imp.rows_unmatched, v_imp.rows_duplicate, v_imp.rows_invalid;
  END IF;

  SELECT employee_id INTO v_who FROM hr.attendance_punches
   WHERE import_id = v_import AND enrol_id = 'T106-ENR-1';
  IF v_who IS DISTINCT FROM v_e1 THEN
    RAISE EXCEPTION 't106_device_ids failed: the known enrol ID resolved to %, expected employee T106-1', v_who;
  END IF;
  SELECT true, employee_id INTO v_found, v_who FROM hr.attendance_punches
   WHERE import_id = v_import AND enrol_id = 'T106-ENR-UNKNOWN';
  IF v_found IS NULL OR v_who IS NOT NULL THEN
    RAISE EXCEPTION 't106_device_ids failed: the unknown enrol ID was not stored unmatched (found %, employee %)', v_found, v_who;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't106_device_ids failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't106_device_ids failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t106_device_ids
