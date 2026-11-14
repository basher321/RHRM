-- t115_day_count: for 2026-11-12 (Thursday) .. 2026-11-15 (Sunday), with Friday and
-- Saturday weekly off: casual (working days) = 200, earned_full (calendar) = 400; a
-- branch holiday on Sunday 2026-11-15 makes the casual count 100.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't115_day_count';

DO $$
DECLARE
  v_sa      uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_emp     uuid;
  v_casual  uuid;
  v_earned  uuid;
  v_n       integer;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't115_day_count failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T115-HO', 'T115 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T115-DV', 'T115 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T115-ZN', 'T115 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T115-BR', 'T115 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T115-1', '1151', '1990-01-01', 'ssc', 'male', '2020-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  SELECT id INTO v_casual FROM hr.leave_types WHERE leave_code = 'casual';
  SELECT id INTO v_earned FROM hr.leave_types WHERE leave_code = 'earned_full';

  v_n := hr.leave_days_x100(v_emp, v_casual, '2026-11-12', '2026-11-15');
  IF v_n IS DISTINCT FROM 200 THEN
    RAISE EXCEPTION 't115_day_count failed: casual Thu-Sun counts %, expected 200', v_n;
  END IF;
  v_n := hr.leave_days_x100(v_emp, v_earned, '2026-11-12', '2026-11-15');
  IF v_n IS DISTINCT FROM 400 THEN
    RAISE EXCEPTION 't115_day_count failed: earned Thu-Sun counts %, expected 400', v_n;
  END IF;

  INSERT INTO hr.holidays (holiday_date, name_en, holiday_kind, office_id)
  VALUES ('2026-11-15', 'T115 Branch Holiday', 'special', v_branch);
  v_n := hr.leave_days_x100(v_emp, v_casual, '2026-11-12', '2026-11-15');
  IF v_n IS DISTINCT FROM 100 THEN
    RAISE EXCEPTION 't115_day_count failed: casual Thu-Sun with a Sunday holiday counts %, expected 100', v_n;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't115_day_count failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't115_day_count failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t115_day_count
