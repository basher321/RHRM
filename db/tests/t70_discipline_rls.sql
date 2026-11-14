-- t70_discipline_rls: a user who can see the employee but has no view on
-- disciplinary_cases sees the postings in the service book but no suspension,
-- charge sheet or punishment rows.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't70_discipline_rls';

DO $$
DECLARE
  v_sa     uuid;
  v_maker  uuid;
  v_role   uuid;
  v_viewer uuid;
  v_vrole  uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_cs     uuid;
  v_id     uuid;
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't70_discipline_rls failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T70-HO', 'T70 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T70-DV', 'T70 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T70-ZN', 'T70 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T70-BR', 'T70 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker for the disciplinary orders.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t70_maker', 'T70 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'disciplinary_cases', r.resource_code = 'disciplinary_cases',
         r.resource_code = 'disciplinary_cases'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'disciplinary_cases');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t70_maker', 'T70 Maker', '$argon2id$t70') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- Viewer: view on employee_records only, scoped to the branch.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t70_viewer', 'T70 Viewer') RETURNING id INTO v_vrole;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_vrole, r.id, true FROM hr.resources r WHERE r.resource_code = 'employee_records';
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t70_viewer', 'T70 Viewer', '$argon2id$t70', v_branch) RETURNING id INTO v_viewer;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_viewer, v_vrole, 'office_tree', v_branch);

  -- Employee with a posting, a charge sheet, a punishment and a suspension.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T70-1', '7001', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'so' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.charge_sheets (order_date, employee_id, allegations, source)
  VALUES ('2026-02-01', v_emp, 'T70 allegation', 'complaint') RETURNING id INTO v_cs;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.charge_sheets SET status = 'issued' WHERE id = v_cs;

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.punishments (order_date, employee_id, charge_sheet_id, punishment_kind, effective_from)
  VALUES ('2026-03-01', v_emp, v_cs, 'censure', '2026-03-01') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.punishments SET status = 'issued' WHERE id = v_id;

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.suspensions (order_date, employee_id, charge_sheet_id, reason, effective_from)
  VALUES ('2026-04-01', v_emp, v_cs, 'T70 pending inquiry', '2026-04-01') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.suspensions SET status = 'issued' WHERE id = v_id;

  -- As the viewer.
  PERFORM set_config('app.user_id', v_viewer::text, true);
  SELECT count(*) INTO v_count FROM hr.service_book(v_emp) b WHERE b.event_kind = 'appointment';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't70_discipline_rls failed: the viewer sees % posting event(s), expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.service_book(v_emp) b
   WHERE b.event_kind IN ('suspension', 'suspension_revoked', 'charge_sheet', 'charge_sheet_decision', 'punishment');
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't70_discipline_rls failed: the viewer sees % disciplinary event(s), expected 0', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't70_discipline_rls failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't70_discipline_rls failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t70_discipline_rls
