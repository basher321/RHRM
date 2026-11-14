-- t45_scale: inside the transaction, generate 5,000 employees with names and postings
-- across 50 test branches (5 zones x 10 branches); v_employee_list for a zonal user
-- returns its rows in under 300 ms and for superadmin all 5,000 rows in under 800 ms.
-- Each read is run once to warm up, then timed; every column is read (row as text).
-- Timings are printed as NOTICE lines.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't45_scale';

DO $$
DECLARE
  c_zonal_ms constant numeric := 300;
  c_all_ms   constant numeric := 800;
  v_sa       uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zones    uuid[] := '{}';
  v_branches uuid[] := '{}';
  v_zone     uuid;
  v_id       uuid;
  z          int;
  b          int;
  v_res      uuid;
  v_role     uuid;
  v_zuser    uuid;
  v_rows     bigint;
  v_len      bigint;
  v_t0       timestamptz;
  v_ms       numeric;
  v_zonal_ms numeric;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't45_scale failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  -- Offices: division > 5 zones > 10 branches each.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T45-HO', 'T45 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T45-DV', 'T45 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  FOR z IN 1..5 LOOP
    INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
    VALUES ('T45-Z' || z, 'T45 Zone ' || z, 'zone', v_div, v_dist) RETURNING id INTO v_zone;
    v_zones := v_zones || v_zone;
    FOR b IN 1..10 LOOP
      INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
      VALUES ('T45-Z' || z || '-B' || b, 'T45 Zone ' || z || ' Branch ' || b, 'branch', v_zone, v_dist)
      RETURNING id INTO v_id;
      v_branches := v_branches || v_id;
    END LOOP;
  END LOOP;

  -- 5,000 employees, 100 per branch, each with a name and a posting.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  SELECT 'T45-' || lpad(g::text, 5, '0'), '4500',
         make_date(1970 + (g % 28), 1 + (g % 12), 1 + (g % 28)), 'ssc',
         CASE WHEN g % 3 = 0 THEN 'female' ELSE 'male' END,
         make_date(2000 + (g % 20), 1 + (g % 12), 1 + (g % 28)),
         v_branches[1 + (g % 50)]
    FROM generate_series(1, 5000) AS g;

  INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
  SELECT e.id, 'T45 Employee ' || e.employee_no, 'T45 Father', 'T45 Mother', e.date_of_birth
    FROM hr.employees e WHERE e.employee_no LIKE 'T45-%';

  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT e.id, e.appointed_office_id,
         (SELECT id FROM hr.designations WHERE desig_code = 'so'),
         (SELECT id FROM hr.posts WHERE post_code = 'second_officer'),
         'appointment', e.joining_date
    FROM hr.employees e WHERE e.employee_no LIKE 'T45-%';

  -- Zonal user: view on employee_records, office_tree on zone 1 (10 branches, 1,000 employees).
  SELECT id INTO v_res FROM hr.resources WHERE resource_code = 'employee_records';
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t45_zonal', 'T45 Zonal Viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view) VALUES (v_role, v_res, true);
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t45_zonal_user', 'T45 Zonal User', '$argon2id$t45', v_zones[1]) RETURNING id INTO v_zuser;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_zuser, v_role, 'office_tree', v_zones[1]);

  -- Zonal user: warm up, then time.
  PERFORM set_config('app.user_id', v_zuser::text, true);
  SELECT count(*), sum(length(v::text)) INTO v_rows, v_len FROM hr.v_employee_list v;
  v_t0 := clock_timestamp();
  SELECT count(*), sum(length(v::text)) INTO v_rows, v_len FROM hr.v_employee_list v;
  v_zonal_ms := round(extract(epoch FROM clock_timestamp() - v_t0) * 1000, 1);
  RAISE NOTICE 't45_scale: zonal user read % rows of v_employee_list in % ms (limit % ms)',
    v_rows, v_zonal_ms, c_zonal_ms;
  IF v_rows <> 1000 THEN
    RAISE EXCEPTION 't45_scale failed: zonal user read % rows, expected 1000', v_rows;
  END IF;

  -- Superadmin: warm up, then time.
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT count(*), sum(length(v::text)) INTO v_rows, v_len FROM hr.v_employee_list v;
  v_t0 := clock_timestamp();
  SELECT count(*), sum(length(v::text)) INTO v_rows, v_len FROM hr.v_employee_list v;
  v_ms := round(extract(epoch FROM clock_timestamp() - v_t0) * 1000, 1);
  RAISE NOTICE 't45_scale: superadmin read % rows of v_employee_list in % ms (limit % ms)',
    v_rows, v_ms, c_all_ms;
  SELECT count(*) INTO v_rows FROM hr.v_employee_list WHERE employee_no LIKE 'T45-%';
  IF v_rows <> 5000 THEN
    RAISE EXCEPTION 't45_scale failed: superadmin sees % of the 5000 test employees', v_rows;
  END IF;

  IF v_zonal_ms >= c_zonal_ms THEN
    RAISE EXCEPTION 't45_scale failed: zonal read took % ms, limit % ms', v_zonal_ms, c_zonal_ms;
  END IF;
  IF v_ms >= c_all_ms THEN
    RAISE EXCEPTION 't45_scale failed: superadmin read took % ms, limit % ms', v_ms, c_all_ms;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't45_scale failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't45_scale failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t45_scale
