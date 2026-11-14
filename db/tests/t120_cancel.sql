-- t120_cancel: dates are relative to today so the test keeps its meaning over time.
-- Cancelling an approved leave that starts in the future adds a 'reversal' credit of its
-- days; cancelling an approved leave that has started fails (23514 "use curtail");
-- curtailing a 10-day earned leave with rejoined_on = from_date + 3 reverses 700.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't120_cancel';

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
  v_earned  uuid;
  v_future  uuid;
  v_started uuid;
  v_long    uuid;
  v_status  text;
  v_today   date := current_date;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't120_cancel failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T120-HO', 'T120 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T120-DV', 'T120 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T120-ZN', 'T120 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T120-BR', 'T120 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t120_maker', 'T120 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  SELECT v_role, r.id, true, r.resource_code = 'leave'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'leave');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t120_maker', 'T120 Maker', '$argon2id$t120') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T120-1', '1201', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  SELECT id INTO v_earned FROM hr.leave_types WHERE leave_code = 'earned_full';
  INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100, remarks)
  VALUES (v_emp, v_earned, v_today - 365, 'opening', 'credit', 5000, 'T120 opening');

  -- Three approved leaves: future (3 days), started (today - 1 .. today + 1) and a past
  -- 10-day leave.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_emp, v_earned, v_today + 10, v_today + 12, 'T120 future') RETURNING id INTO v_future;
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_emp, v_earned, v_today - 1, v_today + 1, 'T120 started') RETURNING id INTO v_started;
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_emp, v_earned, v_today - 30, v_today - 21, 'T120 ten days') RETURNING id INTO v_long;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_applications SET status = 'approved' WHERE id IN (v_future, v_started, v_long);

  -- Cancel the future leave.
  UPDATE hr.leave_applications SET status = 'cancelled' WHERE id = v_future;
  IF NOT EXISTS (SELECT 1 FROM hr.leave_ledger l
                  WHERE l.application_id = v_future AND l.entry_kind = 'reversal' AND l.entry_side = 'credit'
                    AND l.days_x100 = 300) THEN
    RAISE EXCEPTION 't120_cancel failed: cancelling the future leave added no reversal of 300';
  END IF;

  -- Cancelling a started leave fails.
  v_state := NULL;
  BEGIN
    UPDATE hr.leave_applications SET status = 'cancelled' WHERE id = v_started;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't120_cancel failed: a leave that has started was cancelled';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%use curtail%' THEN
    RAISE EXCEPTION 't120_cancel failed: cancelling a started leave expected 23514 "use curtail", got %: %', v_state, v_msg;
  END IF;
  SELECT status INTO v_status FROM hr.leave_applications WHERE id = v_started;
  IF v_status IS DISTINCT FROM 'approved' THEN
    RAISE EXCEPTION 't120_cancel failed: the started leave is %, expected approved', v_status;
  END IF;

  -- Curtail the 10-day leave on day 4.
  UPDATE hr.leave_applications SET status = 'curtailed', rejoined_on = v_today - 27 WHERE id = v_long;
  IF NOT EXISTS (SELECT 1 FROM hr.leave_ledger l
                  WHERE l.application_id = v_long AND l.entry_kind = 'reversal' AND l.entry_side = 'credit'
                    AND l.days_x100 = 700 AND l.entry_date = v_today - 27) THEN
    RAISE EXCEPTION 't120_cancel failed: curtailing 10 days on day 4 did not reverse 700';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't120_cancel failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't120_cancel failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t120_cancel
