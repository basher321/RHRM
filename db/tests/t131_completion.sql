-- t131_completion: two trainees complete a batch on 2026-10-08; each gets a certificate
-- 'TRN-2026-NNNNN' and the two numbers differ. Feedback rating 600 fails (23514 on
-- training_feedback_rating_x100_check); the trainee's own user submits trainee feedback
-- once, a second one fails (23505 on training_feedback_nomination_kind_uq); a colleague's
-- user cannot submit the trainee feedback (42501 "only by the trainee").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't131_completion';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_u1      uuid;
  v_u2      uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_emp     uuid[] := '{}';
  v_id      uuid;
  v_course  uuid;
  v_rti     uuid;
  v_batch   uuid;
  v_nom1    uuid;
  v_c1      text;
  v_c3      text;
  i         int;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't131_completion failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T131-HO', 'T131 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T131-DV', 'T131 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T131-ZN', 'T131 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T131-BR', 'T131 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t131_maker', 'T131 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'training', r.resource_code = 'training'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'training');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t131_maker', 'T131 Maker', '$argon2id$t131') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- Employees: 1 trainee, 2 colleague, 3 second trainee.
  FOR i IN 1..3 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T131-' || i, '131' || i, '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  END LOOP;

  -- Self-service users for the trainee and the colleague.
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t131_trainee', 'T131 Trainee', '$argon2id$t131a', v_emp[1]) RETURNING id INTO v_u1;
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t131_colleague', 'T131 Colleague', '$argon2id$t131b', v_emp[2]) RETURNING id INTO v_u2;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT u.id, ro.id, 'own_record' FROM hr.app_users u, hr.roles ro
   WHERE u.id IN (v_u1, v_u2) AND ro.role_code = 'employee_self_service';

  INSERT INTO hr.training_courses (course_code, title_en, trainee_level)
  VALUES ('T131-C1', 'T131 Course', 'all') RETURNING id INTO v_course;
  SELECT id INTO v_rti FROM hr.training_institutes WHERE institute_code = 'rti';

  -- Batch 2026-10-04 .. 2026-10-08, run to completion.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T131-B1', v_course, v_rti, 'in_house', '2026-10-04', '2026-10-08', 10) RETURNING id INTO v_batch;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_batch;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_batch, v_emp[1]) RETURNING id INTO v_nom1;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_batch, v_emp[3]);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.training_nominations SET status = 'confirmed' WHERE batch_id = v_batch;
  UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_batch;
  UPDATE hr.training_nominations SET status = 'released', release_date = '2026-10-01' WHERE batch_id = v_batch;
  UPDATE hr.training_batches SET status = 'running' WHERE id = v_batch;
  UPDATE hr.training_nominations SET status = 'attended' WHERE batch_id = v_batch;
  UPDATE hr.training_nominations SET status = 'completed', completed_on = '2026-10-08' WHERE batch_id = v_batch;

  SELECT certificate_no INTO v_c1 FROM hr.training_nominations WHERE batch_id = v_batch AND employee_id = v_emp[1];
  SELECT certificate_no INTO v_c3 FROM hr.training_nominations WHERE batch_id = v_batch AND employee_id = v_emp[3];
  IF v_c1 IS NULL OR v_c1 !~ '^TRN-2026-[0-9]{5}$' OR v_c3 IS NULL OR v_c3 !~ '^TRN-2026-[0-9]{5}$' OR v_c1 = v_c3 THEN
    RAISE EXCEPTION 't131_completion failed: certificates are % and %, expected two different TRN-2026-NNNNN', v_c1, v_c3;
  END IF;

  -- Rating 600.
  PERFORM set_config('app.user_id', v_u1::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.training_feedback (nomination_id, feedback_kind, rating_x100) VALUES (v_nom1, 'trainee', 600);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't131_completion failed: a rating of 600 was accepted';
  ELSIF v_state <> '23514' OR v_con IS DISTINCT FROM 'training_feedback_rating_x100_check' THEN
    RAISE EXCEPTION 't131_completion failed: rating 600 expected 23514 on training_feedback_rating_x100_check, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- The trainee's own feedback, once.
  INSERT INTO hr.training_feedback (nomination_id, feedback_kind, rating_x100, comments)
  VALUES (v_nom1, 'trainee', 450, 'T131 useful');
  v_state := NULL;
  BEGIN
    INSERT INTO hr.training_feedback (nomination_id, feedback_kind, rating_x100) VALUES (v_nom1, 'trainee', 300);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't131_completion failed: a second trainee feedback was accepted';
  ELSIF v_state <> '23505' OR v_con IS DISTINCT FROM 'training_feedback_nomination_kind_uq' THEN
    RAISE EXCEPTION 't131_completion failed: second feedback expected 23505 on training_feedback_nomination_kind_uq, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- A colleague cannot give the trainee's feedback.
  PERFORM set_config('app.user_id', v_u2::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.training_feedback (nomination_id, feedback_kind, rating_x100) VALUES (v_nom1, 'trainee', 100);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't131_completion failed: a colleague submitted the trainee feedback';
  ELSIF v_state <> '42501' OR v_msg NOT LIKE '%only by the trainee%' THEN
    RAISE EXCEPTION 't131_completion failed: colleague feedback expected 42501 "only by the trainee", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't131_completion failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't131_completion failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t131_completion
