-- t116_el_accrual: November 2025 (30 days; November 2026 has not ended yet). An
-- employee on duty all month gets an earned_full accrual of 273 (30 x 100 / 11, rounded
-- half up); one with 5 days of approved leave gets 227; a second run adds nothing; a
-- month that has not ended (November 2099) is rejected (22023 "has not ended").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't116_el_accrual';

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
  v_e1      uuid;
  v_e2      uuid;
  v_id      uuid;
  v_earned  uuid;
  v_row     record;
  v_count1  integer;
  v_count2  integer;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't116_el_accrual failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T116-HO', 'T116 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T116-DV', 'T116 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T116-ZN', 'T116 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T116-BR', 'T116 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t116_maker', 'T116 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  SELECT v_role, r.id, true, r.resource_code = 'leave'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'leave');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t116_maker', 'T116 Maker', '$argon2id$t116') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  FOR i IN 1..2 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T116-' || i, '116' || i, '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_id;
    IF i = 1 THEN v_e1 := v_id; ELSE v_e2 := v_id; END IF;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  END LOOP;
  SELECT id INTO v_earned FROM hr.leave_types WHERE leave_code = 'earned_full';

  -- Employee 2: 5 days of approved earned leave in November 2025.
  INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100, remarks)
  VALUES (v_e2, v_earned, '2025-01-01', 'opening', 'credit', 3000, 'T116 opening');
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_e2, v_earned, '2025-11-10', '2025-11-14', 'T116 leave') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_id;

  -- First run.
  SELECT * INTO v_row FROM hr.run_leave_accrual('2025-11-01') x
   WHERE x.employee_id = v_e1 AND x.leave_code = 'earned_full';
  IF v_row.duty_days IS DISTINCT FROM 30 OR v_row.credited_x100 IS DISTINCT FROM 273 THEN
    RAISE EXCEPTION 't116_el_accrual failed: full month gave duty % credit %, expected 30 and 273',
      v_row.duty_days, v_row.credited_x100;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.leave_ledger l
                  WHERE l.employee_id = v_e2 AND l.leave_type_id = v_earned AND l.entry_kind = 'accrual'
                    AND l.period_key = '2025-11' AND l.days_x100 = 227 AND l.entry_date = '2025-11-30') THEN
    RAISE EXCEPTION 't116_el_accrual failed: the employee with 5 days of leave has no 227 accrual for 2025-11';
  END IF;
  SELECT count(*) INTO v_count1 FROM hr.leave_ledger WHERE employee_id IN (v_e1, v_e2);

  -- Second run adds nothing.
  SELECT * INTO v_row FROM hr.run_leave_accrual('2025-11-01') x
   WHERE x.employee_id = v_e2 AND x.leave_code = 'earned_full';
  SELECT count(*) INTO v_count2 FROM hr.leave_ledger WHERE employee_id IN (v_e1, v_e2);
  IF v_row.credited_x100 IS DISTINCT FROM 0 OR v_count2 <> v_count1 THEN
    RAISE EXCEPTION 't116_el_accrual failed: the second run credited % and the ledger went from % to % rows',
      v_row.credited_x100, v_count1, v_count2;
  END IF;

  -- A month that has not ended.
  v_state := NULL;
  BEGIN
    PERFORM count(*) FROM hr.run_leave_accrual('2099-11-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't116_el_accrual failed: accrual for November 2099 was accepted';
  ELSIF v_state <> '22023' OR v_msg NOT LIKE '%has not ended%' THEN
    RAISE EXCEPTION 't116_el_accrual failed: November 2099 expected 22023 "has not ended", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't116_el_accrual failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't116_el_accrual failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t116_el_accrual
