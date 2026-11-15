-- t208_adhoc_scope: eight test employees, four at a branch of zone A and four at a
-- branch of zone B.
--   * A zone A user (employee_records and adhoc_reports view, office tree of zone A)
--     running the 'employees' dataset with employee_no starts_with 'T208-' gets exactly
--     the four zone A employees, all at the zone A branch.
--   * With a new adhoc_max_rows parameter row of 5 (from today, inside the test),
--     superadmin's query over the eight employees returns 5 rows, row_count 5 and
--     truncated true.
-- Needs the seed db/seed/023_reports.sql (dataset 'employees', adhoc_max_rows).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't208_adhoc_scope';

DO $$
DECLARE
  v_sa      uuid;
  v_zoneu   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone_a  uuid;
  v_zone_b  uuid;
  v_br_a    uuid;
  v_br_b    uuid;
  v_id      uuid;
  v_def     jsonb;
  v_res     jsonb;
  v_other   integer;
  i         integer;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't208_adhoc_scope failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  IF NOT EXISTS (SELECT 1 FROM hr.adhoc_datasets WHERE dataset_code = 'employees') THEN
    RAISE EXCEPTION 't208_adhoc_scope failed: ad-hoc dataset employees missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T208-HO', 'T208 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T208-DV', 'T208 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T208-ZA', 'T208 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T208-ZB', 'T208 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T208-BA', 'T208 Branch A', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T208-BB', 'T208 Branch B', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  -- Zone A user.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t208_zone', 'T208 Zone reporter') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, res.id, true FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'adhoc_reports');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t208_zone', 'T208 Zone user', '$argon2id$t208') RETURNING id INTO v_zoneu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_zoneu, v_role, 'office_tree', v_zone_a);

  -- Eight employees: 1-4 at branch A, 5-8 at branch B.
  FOR i IN 1..8 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T208-' || i, '208' || i, '1985-01-01', 'ssc', 'male', '2012-01-01',
            CASE WHEN i <= 4 THEN v_br_a ELSE v_br_b END)
    RETURNING id INTO v_id;
    INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
    VALUES (v_id, 'T208 Employee ' || i, 'T208 Father', 'T208 Mother', '2012-01-01');
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, CASE WHEN i <= 4 THEN v_br_a ELSE v_br_b END, d.id, p.id, 'appointment', '2012-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2012-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  END LOOP;

  v_def := '{"columns":["employee_no","office_name_en"],
             "filters":[{"column":"employee_no","op":"starts_with","value":"T208-"}],
             "sort":[{"column":"employee_no","dir":"asc"}]}'::jsonb;

  -- Zone A user: zone A rows only.
  PERFORM set_config('app.user_id', v_zoneu::text, true);
  v_res := hr.run_adhoc_report(v_def, 'employees');
  SELECT count(*) INTO v_other FROM jsonb_array_elements(v_res -> 'rows') AS x
   WHERE x ->> 'office_name_en' IS DISTINCT FROM 'T208 Branch A';
  IF (v_res ->> 'row_count')::integer <> 4 OR v_other <> 0 THEN
    RAISE EXCEPTION 't208_adhoc_scope failed: the zone A user got % row(s), % outside branch A, expected 4 and 0',
      v_res ->> 'row_count', v_other;
  END IF;

  -- adhoc_max_rows 5: truncated.
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.system_parameters (param_key, category, value_type, param_value, effective_from, description_en)
  VALUES ('adhoc_max_rows', 'functional', 'integer', '5', current_date, 'T208 test limit');
  v_res := hr.run_adhoc_report(v_def, 'employees');
  IF (v_res ->> 'row_count')::integer <> 5 OR jsonb_array_length(v_res -> 'rows') <> 5
     OR NOT (v_res ->> 'truncated')::boolean THEN
    RAISE EXCEPTION 't208_adhoc_scope failed: with adhoc_max_rows 5 over 8 employees got row_count % (% rows) truncated %, expected 5, 5, true',
      v_res ->> 'row_count', jsonb_array_length(v_res -> 'rows'), v_res ->> 'truncated';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't208_adhoc_scope failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't208_adhoc_scope failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t208_adhoc_scope
