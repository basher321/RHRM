-- t220_dated_change: change_employee_name closes the old row the day before (stored
-- effective_to = new start, '[)') and adds the new one; a date not after the current
-- start fails. The same for change_employee_address.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't220_dated_change';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_old    uuid;
  v_new    uuid;
  v_row    record;
  v_name   text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't220_dated_change failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T220-HO', 'T220 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T220-DV', 'T220 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T220-ZN', 'T220 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T220-BR', 'T220 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T220-1', '2201', '1985-01-01', 'ssc', 'female', '2010-01-01', v_branch)
  RETURNING id INTO v_emp;
  INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
  VALUES (v_emp, 'T220 Old Name', 'T220 Father', 'T220 Mother', '2020-01-01')
  RETURNING id INTO v_old;

  -- Name change from 2024-03-01: the old row ends (exclusive) on 2024-03-01.
  v_new := hr.change_employee_name(v_emp, '2024-03-01',
                                   '{"name_en": "T220 New Name", "change_reason": "marriage"}');
  SELECT effective_to INTO v_row FROM hr.employee_names WHERE id = v_old;
  IF v_row.effective_to IS DISTINCT FROM '2024-03-01'::date THEN
    RAISE EXCEPTION 't220_dated_change failed: old name effective_to is %, expected 2024-03-01', v_row.effective_to;
  END IF;
  SELECT name_en, father_name_en, change_reason, effective_from, effective_to INTO v_row
    FROM hr.employee_names WHERE id = v_new;
  IF v_row.name_en <> 'T220 New Name' OR v_row.father_name_en <> 'T220 Father'
     OR v_row.change_reason <> 'marriage' OR v_row.effective_from <> '2024-03-01'
     OR v_row.effective_to IS NOT NULL THEN
    RAISE EXCEPTION 't220_dated_change failed: new name row is %', row_to_json(v_row);
  END IF;
  SELECT (hr.employee_name_on(v_emp, '2024-02-29')).name_en INTO v_name;
  IF v_name <> 'T220 Old Name' THEN
    RAISE EXCEPTION 't220_dated_change failed: name on the day before is %', v_name;
  END IF;
  SELECT (hr.employee_name_on(v_emp, '2024-03-01')).name_en INTO v_name;
  IF v_name <> 'T220 New Name' THEN
    RAISE EXCEPTION 't220_dated_change failed: name on the change date is %', v_name;
  END IF;

  -- Not after the current start (same day, and earlier): refused.
  v_state := NULL;
  BEGIN
    PERFORM hr.change_employee_name(v_emp, '2024-03-01', '{"name_en": "T220 Again"}');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '22023' OR v_msg NOT LIKE '%after the current name%' THEN
    RAISE EXCEPTION 't220_dated_change failed: same-day change expected 22023, got %: %', v_state, v_msg;
  END IF;
  v_state := NULL;
  BEGIN
    PERFORM hr.change_employee_name(v_emp, '2019-12-31', '{"name_en": "T220 Earlier"}');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't220_dated_change failed: a change before the first name was accepted';
  END IF;

  -- An unknown field is refused.
  v_state := NULL;
  BEGIN
    PERFORM hr.change_employee_name(v_emp, '2025-01-01', '{"employee_no": "X"}');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '22023' OR v_msg NOT LIKE '%employee_no%' THEN
    RAISE EXCEPTION 't220_dated_change failed: unknown field expected 22023, got %: %', v_state, v_msg;
  END IF;

  -- Address: the first mailing address is added; a change closes it.
  v_old := hr.change_employee_address(v_emp, 'mailing', '2020-01-01',
             jsonb_build_object('line_en', 'T220 Old Road', 'geo_district_id', v_dist));
  v_new := hr.change_employee_address(v_emp, 'mailing', '2024-06-01', '{"line_en": "T220 New Road"}');
  SELECT effective_to INTO v_row FROM hr.employee_addresses WHERE id = v_old;
  IF v_row.effective_to IS DISTINCT FROM '2024-06-01'::date THEN
    RAISE EXCEPTION 't220_dated_change failed: old address effective_to is %', v_row.effective_to;
  END IF;
  SELECT line_en, geo_district_id, effective_from INTO v_row FROM hr.employee_addresses WHERE id = v_new;
  IF v_row.line_en <> 'T220 New Road' OR v_row.geo_district_id <> v_dist OR v_row.effective_from <> '2024-06-01' THEN
    RAISE EXCEPTION 't220_dated_change failed: new address row is %', row_to_json(v_row);
  END IF;
  v_state := NULL;
  BEGIN
    PERFORM hr.change_employee_address(v_emp, 'mailing', '2024-06-01', '{"line_en": "T220 Same Day"}');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '22023' THEN
    RAISE EXCEPTION 't220_dated_change failed: same-day address change expected 22023, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't220_dated_change failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't220_dated_change failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t220_dated_change
