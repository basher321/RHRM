-- t119_rules: an overlapping application fails (23P01 on leave_applications_no_overlap);
-- maternity for a male employee fails (23514 "gender rule"); a third maternity fails
-- (23514 "times in service"); medical leave without a certificate fails (23514 "needs a
-- certificate").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't119_rules';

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
  v_m       uuid;
  v_f       uuid;
  v_id      uuid;
  v_earned  uuid;
  v_mat     uuid;
  v_med     uuid;
  r         record;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't119_rules failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T119-HO', 'T119 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T119-DV', 'T119 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T119-ZN', 'T119 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T119-BR', 'T119 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t119_maker', 'T119 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  SELECT v_role, res.id, true, res.resource_code = 'leave'
    FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'leave');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t119_maker', 'T119 Maker', '$argon2id$t119') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  FOR r IN SELECT * FROM (VALUES (1, 'male'), (2, 'female')) AS t (n, g) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T119-' || r.n, '119' || r.n, '1988-01-01', 'ssc', r.g, '2015-01-01', v_branch) RETURNING id INTO v_id;
    IF r.n = 1 THEN v_m := v_id; ELSE v_f := v_id; END IF;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2015-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2015-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  END LOOP;
  SELECT id INTO v_earned FROM hr.leave_types WHERE leave_code = 'earned_full';
  SELECT id INTO v_mat    FROM hr.leave_types WHERE leave_code = 'maternity';
  SELECT id INTO v_med    FROM hr.leave_types WHERE leave_code = 'medical';

  PERFORM set_config('app.user_id', v_maker::text, true);

  -- Overlap.
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_m, v_earned, '2026-12-01', '2026-12-05', 'T119 first');
  v_state := NULL;
  BEGIN
    INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
    VALUES (v_m, v_earned, '2026-12-03', '2026-12-07', 'T119 overlapping');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't119_rules failed: an overlapping application was accepted';
  ELSIF v_state <> '23P01' OR v_con IS DISTINCT FROM 'leave_applications_no_overlap' THEN
    RAISE EXCEPTION 't119_rules failed: overlap expected 23P01 on leave_applications_no_overlap, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- Maternity for a male employee.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
    VALUES (v_m, v_mat, '2027-01-01', '2027-01-10', 'T119 maternity male');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't119_rules failed: maternity leave for a male employee was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%gender rule%' THEN
    RAISE EXCEPTION 't119_rules failed: maternity for a male expected 23514 "gender rule", got %: %', v_state, v_msg;
  END IF;

  -- Two approved maternities, then a third.
  FOR r IN SELECT * FROM (VALUES (DATE '2019-01-01', DATE '2019-01-10'), (DATE '2022-01-01', DATE '2022-01-10')) AS t (f, e) LOOP
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
    VALUES (v_f, v_mat, r.f, r.e, 'T119 maternity') RETURNING id INTO v_id;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_id;
  END LOOP;
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
    VALUES (v_f, v_mat, '2026-12-01', '2026-12-10', 'T119 third maternity');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't119_rules failed: a third maternity leave was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%times in service%' THEN
    RAISE EXCEPTION 't119_rules failed: third maternity expected 23514 "times in service", got %: %', v_state, v_msg;
  END IF;

  -- Medical without a certificate.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
    VALUES (v_f, v_med, '2027-02-01', '2027-02-03', 'T119 medical');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't119_rules failed: medical leave without a certificate was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%needs a certificate%' THEN
    RAISE EXCEPTION 't119_rules failed: medical without certificate expected 23514 "needs a certificate", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't119_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't119_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t119_rules
