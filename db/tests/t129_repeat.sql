-- t129_repeat: two employees complete course C on 2040-01-09; a new batch of C starts
-- 2040-06-07 (5 months later). Confirming employee 1 without a reason fails (23514
-- "needs a repeat_override_reason"); with a reason it works and sets repeat_warning.
-- After a newer training_repeat_policy row 'block' (effective 2040-01-01), confirming
-- employee 2 fails (23514 "blocked").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't129_repeat';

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
  v_emp     uuid[] := '{}';
  v_id      uuid;
  v_course  uuid;
  v_rti     uuid;
  v_old     uuid;
  v_new     uuid;
  v_n1      uuid;
  v_n2      uuid;
  v_warn    boolean;
  v_status  text;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't129_repeat failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T129-HO', 'T129 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T129-DV', 'T129 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T129-ZN', 'T129 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T129-BR', 'T129 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- The maker creates batches and nominates; superadmin decides and runs the batch.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t129_maker', 'T129 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'training', r.resource_code = 'training'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'training');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t129_maker', 'T129 Maker', '$argon2id$t129') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  FOR i IN 1..2 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T129-' || i, '129' || i, '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  END LOOP;

  INSERT INTO hr.training_courses (course_code, title_en, trainee_level)
  VALUES ('T129-C1', 'T129 Course', 'all') RETURNING id INTO v_course;
  SELECT id INTO v_rti FROM hr.training_institutes WHERE institute_code = 'rti';

  -- Earlier batch: both employees complete it on 2040-01-09.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T129-OLD', v_course, v_rti, 'in_house', '2040-01-05', '2040-01-09', 10) RETURNING id INTO v_old;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_old;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_old, v_emp[1]), (v_old, v_emp[2]);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.training_nominations SET status = 'confirmed' WHERE batch_id = v_old;
  UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_old;
  UPDATE hr.training_nominations SET status = 'released', release_date = '2040-01-01' WHERE batch_id = v_old;
  UPDATE hr.training_batches SET status = 'running' WHERE id = v_old;
  UPDATE hr.training_nominations SET status = 'attended' WHERE batch_id = v_old;
  UPDATE hr.training_nominations SET status = 'completed', completed_on = '2040-01-09' WHERE batch_id = v_old;
  UPDATE hr.training_batches SET status = 'completed' WHERE id = v_old;

  -- New batch 5 months later.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T129-NEW', v_course, v_rti, 'in_house', '2040-06-07', '2040-06-11', 10) RETURNING id INTO v_new;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_new;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_new, v_emp[1]) RETURNING id INTO v_n1;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_new, v_emp[2]) RETURNING id INTO v_n2;

  -- Policy 'warn': without a reason fails, with a reason works.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.training_nominations SET status = 'confirmed' WHERE id = v_n1;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't129_repeat failed: a repeat was confirmed without a reason under policy warn';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%needs a repeat_override_reason%' THEN
    RAISE EXCEPTION 't129_repeat failed: warn without reason expected 23514 "needs a repeat_override_reason", got %: %', v_state, v_msg;
  END IF;
  UPDATE hr.training_nominations SET status = 'confirmed', repeat_override_reason = 'T129 refresher needed' WHERE id = v_n1;
  SELECT status, repeat_warning INTO v_status, v_warn FROM hr.training_nominations WHERE id = v_n1;
  IF v_status IS DISTINCT FROM 'confirmed' OR v_warn IS DISTINCT FROM true THEN
    RAISE EXCEPTION 't129_repeat failed: with a reason the nomination is % with repeat_warning %, expected confirmed and true',
      v_status, v_warn;
  END IF;

  -- Policy 'block' from 2040-01-01.
  INSERT INTO hr.system_parameters (param_key, category, value_type, param_value, effective_from, description_en)
  VALUES ('training_repeat_policy', 'functional', 'text', 'block', '2040-01-01', 'T129 block policy');
  v_state := NULL;
  BEGIN
    UPDATE hr.training_nominations SET status = 'confirmed', repeat_override_reason = 'T129 try' WHERE id = v_n2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't129_repeat failed: a repeat was confirmed under policy block';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%blocked%' THEN
    RAISE EXCEPTION 't129_repeat failed: block policy expected 23514 "blocked", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't129_repeat failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't129_repeat failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t129_repeat
