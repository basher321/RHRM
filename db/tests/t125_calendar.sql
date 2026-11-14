-- t125_calendar: an item of 3 batches x 25 has total_trainees 75; the same course again
-- fails (23505 on training_calendar_items_calendar_course_uq); the maker (who also holds
-- approve) cannot approve (23514 "maker cannot approve"); after a second user approves,
-- changing an item or the calendar fails (23514 "approved calendar cannot change").
-- Uses fiscal year 2040 (the sample holds 2026).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't125_calendar';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_course  uuid;
  v_cal     uuid;
  v_item    uuid;
  v_total   integer;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't125_calendar failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  -- The maker also holds approve, so the maker-checker rule itself is tested.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t125_maker', 'T125 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, true, true, true FROM hr.resources r WHERE r.resource_code = 'training';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t125_maker', 'T125 Maker', '$argon2id$t125') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.training_courses (course_code, title_en, trainee_level)
  VALUES ('T125-C1', 'T125 Course', 'all') RETURNING id INTO v_course;

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.training_calendars (fiscal_year, remarks) VALUES (2040, 'T125') RETURNING id INTO v_cal;
  INSERT INTO hr.training_calendar_items (calendar_id, course_id, planned_batches, trainees_per_batch)
  VALUES (v_cal, v_course, 3, 25) RETURNING id INTO v_item;
  SELECT total_trainees INTO v_total FROM hr.training_calendar_items WHERE id = v_item;
  IF v_total IS DISTINCT FROM 75 THEN
    RAISE EXCEPTION 't125_calendar failed: total_trainees is %, expected 75', v_total;
  END IF;

  -- The same course twice.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.training_calendar_items (calendar_id, course_id, planned_batches, trainees_per_batch)
    VALUES (v_cal, v_course, 1, 10);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't125_calendar failed: the same course was added twice';
  ELSIF v_state <> '23505' OR v_con IS DISTINCT FROM 'training_calendar_items_calendar_course_uq' THEN
    RAISE EXCEPTION 't125_calendar failed: duplicate course expected 23505 on training_calendar_items_calendar_course_uq, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- The maker cannot approve.
  v_state := NULL;
  BEGIN
    UPDATE hr.training_calendars SET status = 'approved' WHERE id = v_cal;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't125_calendar failed: the maker approved their own calendar';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%maker cannot approve%' THEN
    RAISE EXCEPTION 't125_calendar failed: maker approving expected 23514 "maker cannot approve", got %: %', v_state, v_msg;
  END IF;

  -- A second user approves.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.training_calendars SET status = 'approved' WHERE id = v_cal;

  -- An approved item and calendar cannot change.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.training_calendar_items SET planned_batches = 4 WHERE id = v_item;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't125_calendar failed: an item of an approved calendar was changed';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%approved calendar cannot change%' THEN
    RAISE EXCEPTION 't125_calendar failed: changing an approved item expected 23514 "approved calendar cannot change", got %: %', v_state, v_msg;
  END IF;
  v_state := NULL;
  BEGIN
    UPDATE hr.training_calendars SET remarks = 'T125 changed' WHERE id = v_cal;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't125_calendar failed: an approved calendar was changed';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%approved calendar cannot change%' THEN
    RAISE EXCEPTION 't125_calendar failed: changing an approved calendar expected 23514 "approved calendar cannot change", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't125_calendar failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't125_calendar failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t125_calendar
