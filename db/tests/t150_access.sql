-- t150_access: observations of branch A and branch B (both raised by the division). A
-- branch user of A (own office, view on audit_observations) sees A's observation only; a
-- user without audit_observations view sees none; a self-service employee sees the show
-- cause addressed to them and no observation.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't150_access';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_bu      uuid;
  v_none    uuid;
  v_self    uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_br_a    uuid;
  v_br_b    uuid;
  v_emp     uuid;
  v_oa      uuid;
  v_ob      uuid;
  v_sc      uuid;
  v_count   integer;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't150_access failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T150-HO', 'T150 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T150-DV', 'T150 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T150-ZN', 'T150 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T150-BA', 'T150 Branch A', 'branch', v_zone, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T150-BB', 'T150 Branch B', 'branch', v_zone, v_dist) RETURNING id INTO v_br_b;

  -- Maker.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t150_maker', 'T150 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'audit_observations', r.resource_code = 'audit_observations'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'audit_observations');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t150_maker', 'T150 Maker', '$argon2id$t150') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- Branch A user: view on audit_observations, own office A.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t150_branch', 'T150 Branch') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, r.id, true FROM hr.resources r WHERE r.resource_code = 'audit_observations';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t150_branch', 'T150 Branch User', '$argon2id$t150b') RETURNING id INTO v_bu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_bu, v_role, 'own_office', v_br_a);

  -- A user with employee records only (all offices), no audit_observations.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t150_none', 'T150 No Audit') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, r.id, true FROM hr.resources r WHERE r.resource_code = 'employee_records';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t150_none', 'T150 No Audit User', '$argon2id$t150n') RETURNING id INTO v_none;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_none, v_role, 'all_offices');

  -- An employee at branch A with a self-service user.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T150-1', '1501', '1985-01-01', 'ssc', 'male', '2010-01-01', v_br_a) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_br_a, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t150_self', 'T150 Employee', '$argon2id$t150s', v_emp) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  -- Observations of A and B, raised by the division; a part_2 show cause to the employee.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.audit_observations (source_kind, raised_by_kind, raised_by_office_id, concerned_office_id,
                                     title, description)
  VALUES ('complaint', 'gm_office', v_div, v_br_a, 'T150 complaint A', 'T150') RETURNING id INTO v_oa;
  INSERT INTO hr.audit_observations (source_kind, raised_by_kind, raised_by_office_id, concerned_office_id,
                                     title, description)
  VALUES ('complaint', 'gm_office', v_div, v_br_b, 'T150 complaint B', 'T150') RETURNING id INTO v_ob;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_2' WHERE id = v_oa;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.show_causes (observation_id, to_employee_id, subject, details)
  VALUES (v_oa, v_emp, 'T150 show cause', 'T150 explain') RETURNING id INTO v_sc;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.show_causes SET status = 'issued', reply_due_date = '2026-12-31' WHERE id = v_sc;

  -- Branch A user.
  PERFORM set_config('app.user_id', v_bu::text, true);
  SELECT count(*) INTO v_count FROM hr.audit_observations WHERE id = v_oa;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't150_access failed: the branch user sees % observations of their branch, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.audit_observations WHERE id = v_ob;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't150_access failed: the branch user sees % observations of another branch, expected 0', v_count;
  END IF;

  -- No audit_observations view.
  PERFORM set_config('app.user_id', v_none::text, true);
  SELECT count(*) INTO v_count FROM hr.audit_observations WHERE id IN (v_oa, v_ob);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't150_access failed: a user without audit_observations view sees % observations, expected 0', v_count;
  END IF;

  -- Self-service employee: own show cause, no observation.
  PERFORM set_config('app.user_id', v_self::text, true);
  SELECT count(*) INTO v_count FROM hr.show_causes WHERE id = v_sc;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't150_access failed: the employee sees % show causes addressed to them, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.audit_observations;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't150_access failed: the employee sees % observations, expected 0', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't150_access failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't150_access failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t150_access
