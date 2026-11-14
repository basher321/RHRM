-- t124_unpaid: approved leave without pay 2026-11-02..04 (3 calendar days) and study
-- leave (half pay) 2026-11-09..10 (2 days) appear in hr.v_monthly_unpaid_leave for
-- 2026-11 with unpaid_days_x100 300 and half_pay_days_x100 200 (3 and 2 days).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't124_unpaid';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_emp     uuid;
  v_app     uuid;
  v_row     record;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't124_unpaid failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T124-HO', 'T124 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T124-DV', 'T124 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T124-ZN', 'T124 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T124-BR', 'T124 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t124_maker', 'T124 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  SELECT v_role, res.id, true, res.resource_code = 'leave'
    FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'leave');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t124_maker', 'T124 Maker', '$argon2id$t124') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T124-1', '1241', '1990-01-01', 'ssc', 'female', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  FOR r IN SELECT * FROM (VALUES ('without_pay', DATE '2026-11-02', DATE '2026-11-04'),
                                 ('study',       DATE '2026-11-09', DATE '2026-11-10')) AS t (code, f, e) LOOP
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
    SELECT v_emp, lt.id, r.f, r.e, 'T124 ' || r.code FROM hr.leave_types lt WHERE lt.leave_code = r.code
    RETURNING id INTO v_app;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_app;
  END LOOP;

  SELECT * INTO v_row FROM hr.v_monthly_unpaid_leave u
   WHERE u.employee_id = v_emp AND u.year = 2026 AND u.month = 11;
  IF v_row.employee_id IS NULL OR v_row.unpaid_days_x100 IS DISTINCT FROM 300
     OR v_row.half_pay_days_x100 IS DISTINCT FROM 200 THEN
    RAISE EXCEPTION 't124_unpaid failed: 2026-11 shows unpaid % and half pay %, expected 300 and 200',
      v_row.unpaid_days_x100, v_row.half_pay_days_x100;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't124_unpaid failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't124_unpaid failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t124_unpaid
