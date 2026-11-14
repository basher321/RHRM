-- t102_service_book: hr.service_book shows the grade, step and basic valid on each
-- event date and a 'pay_fixation' row with readable text for each issued fixation
-- ('Initial pay fixed at grade 9 step 1, Tk 22,000', 'Annual increment to step 2,
-- Tk 23,100').
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't102_service_book';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_br1     uuid;
  v_br2     uuid;
  v_g9      uuid;
  v_emp     uuid;
  v_officer uuid;
  v_post    uuid;
  v_p1      uuid;
  v_id      uuid;
  v_kinds   text[];
  v_row     record;
  v_count   int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't102_service_book failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T102-HO', 'T102 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T102-DV', 'T102 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T102-ZN', 'T102 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T102-B1', 'T102 Branch 1', 'branch', v_zone, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T102-B2', 'T102 Branch 2', 'branch', v_zone, v_dist) RETURNING id INTO v_br2;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t102_maker', 'T102 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'pay_fixation', r.resource_code = 'pay_fixation', false
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t102_maker', 'T102 Maker', '$argon2id$t102') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  SELECT g.id INTO v_g9 FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = 9;
  SELECT id INTO v_officer FROM hr.designations WHERE desig_code = 'officer';
  SELECT id INTO v_post    FROM hr.posts WHERE post_code = 'second_officer';

  -- Appointment 2015-01-01 at branch 1, transfer 2018-01-01 to branch 2.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T102-1', '1021', '1990-01-01', 'ssc', 'male', '2015-01-01', v_br1) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_emp, v_br1, v_officer, v_post, 'appointment', '2015-01-01') RETURNING id INTO v_p1;
  UPDATE hr.employee_postings SET effective_to = '2018-01-01' WHERE id = v_p1;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_emp, v_br2, v_officer, v_post, 'transfer', '2018-01-01');
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2015-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Initial grade 9 step 1 from 2015-01-01, increment to step 2 on 2016-07-01.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind,
                                order_no, effective_from)
  VALUES (v_emp, v_g9, 1, 2200000, 'initial', 'T102-NP-1', '2015-01-01') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind,
                                order_no, effective_from)
  VALUES (v_emp, v_g9, 2, 2310000, 'annual_increment', 'T102-IN-1', '2016-07-01') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;

  SELECT array_agg(b.event_kind ORDER BY b.event_date, b.sort_key) INTO v_kinds FROM hr.service_book(v_emp) b;
  IF v_kinds IS DISTINCT FROM ARRAY['appointment', 'pay_fixation', 'pay_fixation', 'transfer'] THEN
    RAISE EXCEPTION 't102_service_book failed: events came back as %', v_kinds;
  END IF;

  SELECT * INTO v_row FROM hr.service_book(v_emp) b WHERE b.event_kind = 'appointment';
  IF v_row.grade_no IS DISTINCT FROM 9::smallint OR v_row.step_no IS DISTINCT FROM 1::smallint
     OR v_row.basic_poisha IS DISTINCT FROM 2200000::bigint THEN
    RAISE EXCEPTION 't102_service_book failed: appointment shows grade % step % basic %',
      v_row.grade_no, v_row.step_no, v_row.basic_poisha;
  END IF;
  SELECT * INTO v_row FROM hr.service_book(v_emp) b WHERE b.event_kind = 'transfer';
  IF v_row.grade_no IS DISTINCT FROM 9::smallint OR v_row.step_no IS DISTINCT FROM 2::smallint
     OR v_row.basic_poisha IS DISTINCT FROM 2310000::bigint THEN
    RAISE EXCEPTION 't102_service_book failed: transfer shows grade % step % basic %',
      v_row.grade_no, v_row.step_no, v_row.basic_poisha;
  END IF;

  SELECT * INTO v_row FROM hr.service_book(v_emp) b WHERE b.event_kind = 'pay_fixation' AND b.order_no = 'T102-NP-1';
  IF v_row.particulars IS DISTINCT FROM 'Initial pay fixed at grade 9 step 1, Tk 22,000'
     OR v_row.basic_poisha IS DISTINCT FROM 2200000::bigint THEN
    RAISE EXCEPTION 't102_service_book failed: initial fixation row is "%" (basic %)', v_row.particulars, v_row.basic_poisha;
  END IF;
  SELECT * INTO v_row FROM hr.service_book(v_emp) b WHERE b.event_kind = 'pay_fixation' AND b.order_no = 'T102-IN-1';
  IF v_row.particulars IS DISTINCT FROM 'Annual increment to step 2, Tk 23,100'
     OR v_row.event_date IS DISTINCT FROM DATE '2016-07-01'
     OR v_row.step_no IS DISTINCT FROM 2::smallint THEN
    RAISE EXCEPTION 't102_service_book failed: increment row is "%" on % (step %)',
      v_row.particulars, v_row.event_date, v_row.step_no;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't102_service_book failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't102_service_book failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t102_service_book
