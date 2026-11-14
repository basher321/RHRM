-- t118_apply_approve: the maker (who also holds approve) submits 2 earned days; the
-- submitter cannot approve (23514 "submitter cannot decide"); another approver approves;
-- a 'taken' debit of 200 appears and the balance falls from 600 to 400; approving 10
-- days against the remaining 4 fails (23514 "Not enough").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't118_apply_approve';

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
  v_app     uuid;
  v_app2    uuid;
  v_bal     integer;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't118_apply_approve failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T118-HO', 'T118 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T118-DV', 'T118 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T118-ZN', 'T118 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T118-BR', 'T118 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- The maker also holds approve, so the submitter rule itself is tested.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t118_maker', 'T118 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'leave', r.resource_code = 'leave', r.resource_code = 'leave'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'leave');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t118_maker', 'T118 Maker', '$argon2id$t118') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T118-1', '1181', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  SELECT id INTO v_earned FROM hr.leave_types WHERE leave_code = 'earned_full';

  -- Opening balance of 6 days.
  INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100, remarks)
  VALUES (v_emp, v_earned, '2026-01-01', 'opening', 'credit', 600, 'T118 opening');

  -- Submit 2 days; the submitter cannot approve.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_emp, v_earned, '2026-12-01', '2026-12-02', 'T118 two days') RETURNING id INTO v_app;
  v_state := NULL;
  BEGIN
    UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_app;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't118_apply_approve failed: the submitter approved their own application';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%submitter cannot decide%' THEN
    RAISE EXCEPTION 't118_apply_approve failed: submitter approving expected 23514 "submitter cannot decide", got %: %', v_state, v_msg;
  END IF;

  -- Another approver approves.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_app;
  IF NOT EXISTS (SELECT 1 FROM hr.leave_ledger l
                  WHERE l.application_id = v_app AND l.entry_kind = 'taken' AND l.entry_side = 'debit'
                    AND l.days_x100 = 200 AND l.entry_date = '2026-12-01') THEN
    RAISE EXCEPTION 't118_apply_approve failed: no taken debit of 200 on 2026-12-01 for the approved application';
  END IF;
  v_bal := hr.leave_balance_x100(v_emp, v_earned, '2026-12-01');
  IF v_bal IS DISTINCT FROM 400 THEN
    RAISE EXCEPTION 't118_apply_approve failed: balance after approval is %, expected 400', v_bal;
  END IF;

  -- Too little balance.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_emp, v_earned, '2026-12-10', '2026-12-19', 'T118 ten days') RETURNING id INTO v_app2;
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_app2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't118_apply_approve failed: 10 days were approved against a balance of 4';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE 'Not enough%' THEN
    RAISE EXCEPTION 't118_apply_approve failed: low balance expected 23514 "Not enough", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't118_apply_approve failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't118_apply_approve failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t118_apply_approve
