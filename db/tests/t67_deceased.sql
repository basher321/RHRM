-- t67_deceased: a deceased separation with date_of_death <> effective_date fails
-- (23514); a valid one, once issued, sets status 'deceased'.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't67_deceased';

DO $$
DECLARE
  v_sa     uuid;
  v_maker  uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_sep    uuid;
  v_status text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't67_deceased failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T67-HO', 'T67 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T67-DV', 'T67 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T67-ZN', 'T67 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T67-BR', 'T67 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t67_maker', 'T67 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'service_events', r.resource_code = 'service_events',
         r.resource_code = 'service_events'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'service_events');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t67_maker', 'T67 Maker', '$argon2id$t67') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T67-1', '6701', '1980-01-01', 'ssc', 'male', '2005-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2005-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'so' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2005-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  PERFORM set_config('app.user_id', v_maker::text, true);

  -- date_of_death differs from effective_date.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, date_of_death)
    VALUES ('2026-07-05', v_emp, 'deceased', '2026-07-02', '2026-07-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't67_deceased failed: a deceased separation with a different date_of_death was accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't67_deceased failed: mismatched date_of_death expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- A valid one.
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, date_of_death)
  VALUES ('2026-07-05', v_emp, 'deceased', '2026-07-01', '2026-07-01') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;

  SELECT st.status_code INTO v_status
    FROM hr.employees e JOIN hr.employment_statuses st ON st.id = e.current_status_id WHERE e.id = v_emp;
  IF v_status IS DISTINCT FROM 'deceased' THEN
    RAISE EXCEPTION 't67_deceased failed: status after the deceased separation is %, expected deceased', v_status;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't67_deceased failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't67_deceased failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t67_deceased
