-- t126_batch_order: end before start fails (23514 on training_batches_dates_ck);
-- ordering with no confirmed nomination fails (23514 "at least one confirmed"); the
-- maker (who also holds approve) cannot issue the order (23514 "maker cannot issue"); a
-- second user issues it and order_no ('HRD-...'), order_date and issued_by are filled;
-- planned -> completed fails with a message naming both statuses.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't126_batch_order';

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
  v_course  uuid;
  v_rti     uuid;
  v_batch   uuid;
  v_batch2  uuid;
  v_row     hr.training_batches%ROWTYPE;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't126_batch_order failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T126-HO', 'T126 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T126-DV', 'T126 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T126-ZN', 'T126 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T126-BR', 'T126 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t126_maker', 'T126 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'training', r.resource_code = 'training', r.resource_code = 'training'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'training');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t126_maker', 'T126 Maker', '$argon2id$t126') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T126-1', '1261', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  INSERT INTO hr.training_courses (course_code, title_en, trainee_level)
  VALUES ('T126-C1', 'T126 Course', 'all') RETURNING id INTO v_course;
  SELECT id INTO v_rti FROM hr.training_institutes WHERE institute_code = 'rti';

  PERFORM set_config('app.user_id', v_maker::text, true);

  -- End before start.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
    VALUES ('T126-BAD', v_course, v_rti, 'in_house', '2040-08-09', '2040-08-05', 10);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't126_batch_order failed: a batch ending before it starts was accepted';
  ELSIF v_state <> '23514' OR v_con IS DISTINCT FROM 'training_batches_dates_ck' THEN
    RAISE EXCEPTION 't126_batch_order failed: end before start expected 23514 on training_batches_dates_ck, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T126-B1', v_course, v_rti, 'in_house', '2040-08-05', '2040-08-09', 10) RETURNING id INTO v_batch;
  UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_batch;

  -- No confirmed nomination yet.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_batch;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't126_batch_order failed: an order was issued with no confirmed nomination';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%at least one confirmed%' THEN
    RAISE EXCEPTION 't126_batch_order failed: order without confirmations expected 23514 "at least one confirmed", got %: %', v_state, v_msg;
  END IF;

  -- One confirmed nomination; the maker cannot issue the order.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_batch, v_emp);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.training_nominations SET status = 'confirmed' WHERE batch_id = v_batch;
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_batch;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't126_batch_order failed: the maker issued their own training order';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%maker cannot issue%' THEN
    RAISE EXCEPTION 't126_batch_order failed: maker ordering expected 23514 "maker cannot issue", got %: %', v_state, v_msg;
  END IF;

  -- A second user issues the order.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_batch;
  SELECT * INTO v_row FROM hr.training_batches WHERE id = v_batch;
  IF v_row.status <> 'ordered' OR v_row.order_no IS NULL OR v_row.order_no NOT LIKE 'HRD-%'
     OR v_row.order_date IS NULL OR v_row.issued_by IS DISTINCT FROM v_sa OR v_row.issued_at IS NULL THEN
    RAISE EXCEPTION 't126_batch_order failed: after ordering status % order_no % order_date % issued_by %',
      v_row.status, v_row.order_no, v_row.order_date, v_row.issued_by;
  END IF;

  -- An invalid transition names both statuses.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.training_batches (batch_code, course_id, institute_id, delivery, start_date, end_date, capacity)
  VALUES ('T126-B2', v_course, v_rti, 'in_house', '2040-09-05', '2040-09-09', 10) RETURNING id INTO v_batch2;
  v_state := NULL;
  BEGIN
    UPDATE hr.training_batches SET status = 'completed' WHERE id = v_batch2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't126_batch_order failed: planned -> completed was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%planned%' OR v_msg NOT LIKE '%completed%' THEN
    RAISE EXCEPTION 't126_batch_order failed: planned -> completed expected 23514 naming both statuses, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't126_batch_order failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't126_batch_order failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t126_batch_order
