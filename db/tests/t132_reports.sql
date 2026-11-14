-- t132_reports: the employee's training history shows one completed batch (with its
-- certificate) and one external training; v_courses_not_arranged lists a course planned
-- for 2 batches in fiscal year 2040 with 1 actual batch; fy_training_summary(2040)
-- counts 1 in-house batch and 1 participant for the test category.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't132_reports';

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
  v_c1      uuid;
  v_c2      uuid;
  v_rti     uuid;
  v_batch   uuid;
  v_cal     uuid;
  v_item    uuid;
  v_n       integer;
  v_row     record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't132_reports failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T132-HO', 'T132 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T132-DV', 'T132 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T132-ZN', 'T132 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T132-BR', 'T132 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t132_maker', 'T132 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'training', r.resource_code = 'training'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'training');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t132_maker', 'T132 Maker', '$argon2id$t132') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T132-1', '1321', '1990-01-01', 'ssc', 'female', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  INSERT INTO hr.training_courses (course_code, title_en, category, trainee_level, duration_value, duration_unit)
  VALUES ('T132-C1', 'T132 Course One', 'T132 Category', 'all', 5, 'days') RETURNING id INTO v_c1;
  INSERT INTO hr.training_courses (course_code, title_en, category, trainee_level)
  VALUES ('T132-C2', 'T132 Course Two', 'T132 Other', 'all') RETURNING id INTO v_c2;
  SELECT id INTO v_rti FROM hr.training_institutes WHERE institute_code = 'rti';

  -- External training.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.employee_external_trainings (employee_id, course_title, institute_text, from_date, to_date)
  VALUES (v_emp, 'T132 External Course', 'T132 Institute', '2019-02-03', '2019-02-07');

  -- A completed batch of course 1 in fiscal year 2040 (2040-07-08 .. 2040-07-12).
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T132-B1', v_c1, v_rti, 'in_house', '2040-07-08', '2040-07-12', 10) RETURNING id INTO v_batch;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_batch;
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_batch, v_emp);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.training_nominations SET status = 'confirmed' WHERE batch_id = v_batch;
  UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_batch;
  UPDATE hr.training_nominations SET status = 'released', release_date = '2040-07-01' WHERE batch_id = v_batch;
  UPDATE hr.training_batches SET status = 'running' WHERE id = v_batch;
  UPDATE hr.training_nominations SET status = 'attended' WHERE batch_id = v_batch;
  UPDATE hr.training_nominations SET status = 'completed', completed_on = '2040-07-12' WHERE batch_id = v_batch;
  UPDATE hr.training_batches SET status = 'completed' WHERE id = v_batch;

  -- History: one batch row (with a certificate) and one external row.
  SELECT count(*) INTO v_n FROM hr.v_employee_training_history
   WHERE employee_id = v_emp AND source = 'batch' AND certificate_no LIKE 'TRN-2040-%';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't132_reports failed: history shows % completed batch rows with a certificate, expected 1', v_n;
  END IF;
  SELECT count(*) INTO v_n FROM hr.v_employee_training_history
   WHERE employee_id = v_emp AND source = 'external' AND course_title = 'T132 External Course';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't132_reports failed: history shows % external rows, expected 1', v_n;
  END IF;

  -- Calendar 2040: course 2 planned for 2 batches, 1 arranged.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.training_calendars (fiscal_year, remarks) VALUES (2040, 'T132') RETURNING id INTO v_cal;
  INSERT INTO hr.training_calendar_items (calendar_id, course_id, planned_batches, trainees_per_batch)
  VALUES (v_cal, v_c2, 2, 20) RETURNING id INTO v_item;
  INSERT INTO hr.training_batches (batch_code, course_id, calendar_item_id, institute_id, delivery,
                                   start_date, end_date, capacity)
  VALUES ('T132-B2', v_c2, v_item, v_rti, 'external', '2040-09-02', '2040-09-06', 20);
  SELECT * INTO v_row FROM hr.v_courses_not_arranged WHERE calendar_item_id = v_item;
  IF v_row.calendar_item_id IS NULL OR v_row.planned_batches <> 2 OR v_row.actual_batches <> 1 THEN
    RAISE EXCEPTION 't132_reports failed: not-arranged row planned % actual %, expected 2 and 1',
      v_row.planned_batches, v_row.actual_batches;
  END IF;

  -- FY 2040 summary for the test category.
  SELECT * INTO v_row FROM hr.fy_training_summary(2040::smallint) s
   WHERE s.fiscal_year = 2040 AND s.category = 'T132 Category';
  IF v_row.fiscal_year IS NULL OR v_row.in_house_batches <> 1 OR v_row.participants <> 1 THEN
    RAISE EXCEPTION 't132_reports failed: FY 2040 summary in_house % participants %, expected 1 and 1',
      v_row.in_house_batches, v_row.participants;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't132_reports failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't132_reports failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t132_reports
