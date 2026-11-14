-- t117_casual_year: employee A gets the 2026 casual credit (2000) and takes 2 working
-- days (200); employee B joins through an appointment on 2026-07-01 and gets 1000
-- (20 x 6 remaining months / 12); run_casual_leave_year(2027) lapses A's 2026 remainder
-- (1800, period '2026 lapse') and credits 2000 (period '2027'); a rerun adds nothing.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't117_casual_year';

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
  v_a       uuid;
  v_b       uuid;
  v_id      uuid;
  v_casual  uuid;
  v_appt    uuid;
  v_row     record;
  v_count1  integer;
  v_count2  integer;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't117_casual_year failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T117-HO', 'T117 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T117-DV', 'T117 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T117-ZN', 'T117 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T117-BR', 'T117 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: create on leave and on service_events (appointments).
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t117_maker', 'T117 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code = 'service_events'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'leave', 'service_events');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t117_maker', 'T117 Maker', '$argon2id$t117') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  SELECT id INTO v_casual FROM hr.leave_types WHERE leave_code = 'casual';

  -- Employee A, in service since 2020.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T117-A', '1171', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_a;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_a, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_a, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- 2026 credit, then 2 working days of casual leave (Mon 2026-11-16 .. Tue 2026-11-17).
  SELECT * INTO v_row FROM hr.run_casual_leave_year(2026::smallint) x WHERE x.employee_id = v_a;
  IF v_row.credited_x100 IS DISTINCT FROM 2000 THEN
    RAISE EXCEPTION 't117_casual_year failed: the 2026 run credited % to A, expected 2000', v_row.credited_x100;
  END IF;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_a, v_casual, '2026-11-16', '2026-11-17', 'T117 casual') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_id;

  -- Employee B joins on 2026-07-01 through an appointment.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T117-B', '1172', '1998-01-01', 'ssc', 'female', '2026-07-01', v_branch) RETURNING id INTO v_b;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.appointments (order_no, order_date, candidate_name_en, father_name_en, address_text,
                               office_id, designation_id, post_id, class_id, join_by_date)
  SELECT 'T117-AP-1', '2026-06-15', 'T117 Candidate B', 'T117 Father', 'T117 Address',
         v_branch, d.id, p.id, c.id, '2026-07-15'
    FROM hr.designations d, hr.posts p, hr.employee_classes c
   WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer' AND c.class_code = 'permanent'
  RETURNING id INTO v_appt;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.appointments SET status = 'issued' WHERE id = v_appt;
  UPDATE hr.appointments SET status = 'joined', employee_id = v_b, joined_on = '2026-07-01' WHERE id = v_appt;

  IF NOT EXISTS (SELECT 1 FROM hr.leave_ledger l
                  WHERE l.employee_id = v_b AND l.leave_type_id = v_casual AND l.entry_kind = 'accrual'
                    AND l.period_key = '2026' AND l.days_x100 = 1000 AND l.entry_date = '2026-07-01') THEN
    RAISE EXCEPTION 't117_casual_year failed: the July joiner has no casual credit of 1000 for 2026';
  END IF;

  -- Year 2027: A's 2026 remainder (2000 - 200) lapses, 2000 is credited.
  SELECT * INTO v_row FROM hr.run_casual_leave_year(2027::smallint) x WHERE x.employee_id = v_a;
  IF v_row.lapsed_x100 IS DISTINCT FROM 1800 OR v_row.credited_x100 IS DISTINCT FROM 2000 THEN
    RAISE EXCEPTION 't117_casual_year failed: 2027 run for A lapsed % credited %, expected 1800 and 2000',
      v_row.lapsed_x100, v_row.credited_x100;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.leave_ledger l
                  WHERE l.employee_id = v_a AND l.entry_kind = 'lapsed' AND l.entry_side = 'debit'
                    AND l.period_key = '2026 lapse' AND l.days_x100 = 1800 AND l.entry_date = '2026-12-31')
     OR NOT EXISTS (SELECT 1 FROM hr.leave_ledger l
                     WHERE l.employee_id = v_a AND l.entry_kind = 'accrual' AND l.entry_side = 'credit'
                       AND l.period_key = '2027' AND l.days_x100 = 2000 AND l.entry_date = '2027-01-01') THEN
    RAISE EXCEPTION 't117_casual_year failed: the 2026 lapse or 2027 credit rows for A are missing or wrong';
  END IF;

  -- A rerun adds nothing.
  SELECT count(*) INTO v_count1 FROM hr.leave_ledger WHERE employee_id IN (v_a, v_b);
  SELECT * INTO v_row FROM hr.run_casual_leave_year(2027::smallint) x WHERE x.employee_id = v_a;
  SELECT count(*) INTO v_count2 FROM hr.leave_ledger WHERE employee_id IN (v_a, v_b);
  IF v_row.credited_x100 IS DISTINCT FROM 0 OR v_row.lapsed_x100 IS DISTINCT FROM 0 OR v_count2 <> v_count1 THEN
    RAISE EXCEPTION 't117_casual_year failed: the rerun credited % lapsed % and the ledger went from % to % rows',
      v_row.credited_x100, v_row.lapsed_x100, v_count1, v_count2;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't117_casual_year failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't117_casual_year failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t117_casual_year
