-- t207_adhoc_safe: hr.run_adhoc_report on the 'employees' dataset (hr.v_employee_list),
-- with two test employees, 'Rafiqul Islam' (T207-1) and 'Karim Uddin' (T207-2):
--   * A valid definition (employee_no starts_with 'T207-', sorted) returns both rows.
--   * An unknown column ('salary') fails with 22023 'unknown column'; an unknown op
--     ('regex') fails with 22023 'unknown op'; naming the column 'nid_enc' fails with
--     22023 'unknown column'; registering 'nid_enc' as a dataset column fails with 23514.
--   * The value x'; DROP TABLE hr.employees; -- is a literal: 0 rows, and hr.employees
--     still exists.
--   * A 'like' filter with the wildcard 'Ra*' on name_en returns 'Rafiqul Islam' and not
--     'Karim Uddin'.
-- Needs the seed db/seed/023_reports.sql (dataset 'employees').
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't207_adhoc_safe';

DO $$
DECLARE
  v_sa      uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_id      uuid;
  v_ds      uuid;
  v_res     jsonb;
  v_def     jsonb;
  v_label   text;
  r         record;
  v_state   text;
  v_msg     text;
  v_cons    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't207_adhoc_safe failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_ds FROM hr.adhoc_datasets WHERE dataset_code = 'employees';
  IF v_ds IS NULL THEN
    RAISE EXCEPTION 't207_adhoc_safe failed: ad-hoc dataset employees missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T207-HO', 'T207 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T207-DV', 'T207 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T207-ZN', 'T207 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T207-BR', 'T207 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  FOR r IN SELECT * FROM (VALUES (1, 'Rafiqul Islam'), (2, 'Karim Uddin')) AS t (n, name) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T207-' || r.n, '207' || r.n, '1985-01-01', 'ssc', 'male', '2012-01-01', v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
    VALUES (v_id, r.name, 'T207 Father', 'T207 Mother', '2012-01-01');
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2012-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2012-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  END LOOP;

  -- A valid definition.
  v_res := hr.run_adhoc_report(
    '{"columns":["employee_no","name_en"],
      "filters":[{"column":"employee_no","op":"starts_with","value":"T207-"}],
      "match":"all",
      "sort":[{"column":"employee_no","dir":"asc"}]}'::jsonb, 'employees');
  IF (v_res ->> 'row_count')::integer <> 2 OR (v_res ->> 'truncated')::boolean
     OR v_res -> 'rows' -> 0 ->> 'employee_no' <> 'T207-1' OR v_res -> 'rows' -> 1 ->> 'employee_no' <> 'T207-2' THEN
    RAISE EXCEPTION 't207_adhoc_safe failed: the valid definition returned %', v_res;
  END IF;

  -- Rejected definitions.
  FOR r IN SELECT * FROM (VALUES
      ('unknown column', '{"columns":["employee_no","salary"]}', 'unknown column%', 1),
      ('unknown op',     '{"filters":[{"column":"employee_no","op":"regex","value":"^T207"}]}', 'unknown op%', 2),
      ('_enc column',    '{"columns":["employee_no","nid_enc"]}', 'unknown column%', 3)) AS t (label, def, pattern, n)
    ORDER BY n
  LOOP
    v_label := r.label;
    v_state := NULL;
    BEGIN
      v_res := hr.run_adhoc_report(r.def::jsonb, 'employees');
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
    END;
    IF v_state IS NULL THEN
      RAISE EXCEPTION 't207_adhoc_safe failed: a definition with an % was accepted', v_label;
    ELSIF v_state <> '22023' OR v_msg NOT LIKE r.pattern THEN
      RAISE EXCEPTION 't207_adhoc_safe failed: % expected 22023 "%", got %: %', v_label, r.pattern, v_state, v_msg;
    END IF;
  END LOOP;

  -- An _enc column can never be registered on a dataset.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.adhoc_dataset_columns (dataset_id, column_name, label_en, data_type)
    VALUES (v_ds, 'nid_enc', 'NID', 'text');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_cons = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't207_adhoc_safe failed: nid_enc was registered as an ad-hoc column';
  ELSIF v_state <> '23514' OR NOT (v_msg LIKE '%nid_enc%'
                                   OR v_cons IS NOT DISTINCT FROM 'adhoc_dataset_columns_not_sensitive_ck') THEN
    RAISE EXCEPTION 't207_adhoc_safe failed: registering nid_enc expected 23514, got % (%): %', v_state, v_cons, v_msg;
  END IF;

  -- The injection value is a literal.
  v_def := jsonb_build_object('columns', jsonb_build_array('employee_no', 'name_en'),
                              'filters', jsonb_build_array(jsonb_build_object(
                                'column', 'name_en', 'op', '=', 'value', 'x''; DROP TABLE hr.employees; --')));
  v_res := hr.run_adhoc_report(v_def, 'employees');
  IF (v_res ->> 'row_count')::integer <> 0 THEN
    RAISE EXCEPTION 't207_adhoc_safe failed: the injection value matched % row(s)', v_res ->> 'row_count';
  END IF;
  IF to_regclass('hr.employees') IS NULL THEN
    RAISE EXCEPTION 't207_adhoc_safe failed: hr.employees no longer exists';
  END IF;

  -- Wildcard: Ra* matches Rafiqul, not Karim.
  v_res := hr.run_adhoc_report(
    '{"columns":["employee_no","name_en"],
      "filters":[{"column":"employee_no","op":"starts_with","value":"T207-"},
                 {"column":"name_en","op":"like","value":"Ra*"}],
      "match":"all"}'::jsonb, 'employees');
  IF (v_res ->> 'row_count')::integer <> 1 OR v_res -> 'rows' -> 0 ->> 'name_en' <> 'Rafiqul Islam' THEN
    RAISE EXCEPTION 't207_adhoc_safe failed: like Ra* returned %, expected only Rafiqul Islam', v_res;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't207_adhoc_safe failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't207_adhoc_safe failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t207_adhoc_safe
