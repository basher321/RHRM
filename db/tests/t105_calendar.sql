-- t105_calendar: hr.shift_for returns the employee override over the office shift (and
-- the office shift over 'general'); an overlapping office shift row fails (23P01 on
-- office_shift_assignments_no_overlap); a zone holiday applies to that zone's branch and
-- not to a branch of another zone; Friday 2026-11-13 is a weekly off and Tuesday
-- 2026-11-10 is not.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't105_calendar';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone_a uuid;
  v_zone_b uuid;
  v_br_a   uuid;
  v_br_b   uuid;
  v_s_off  uuid;
  v_s_emp  uuid;
  v_emp    uuid;
  v_code   text;
  v_state  text;
  v_msg    text;
  v_con    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't105_calendar failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T105-HO', 'T105 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T105-DV', 'T105 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T105-ZA', 'T105 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T105-ZB', 'T105 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T105-BA', 'T105 Branch A', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T105-BB', 'T105 Branch B', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  INSERT INTO hr.shifts (shift_code, name_en, start_time, end_time)
  VALUES ('t105_office', 'T105 Office Shift', '08:00', '16:00') RETURNING id INTO v_s_off;
  INSERT INTO hr.shifts (shift_code, name_en, start_time, end_time)
  VALUES ('t105_employee', 'T105 Employee Shift', '10:00', '18:00') RETURNING id INTO v_s_emp;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T105-1', '1051', '1990-01-01', 'ssc', 'male', '2020-01-01', v_br_a) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_br_a, d.id, p.id, 'appointment', '2020-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- No assignment, no override -> 'general'.
  v_code := (hr.shift_for(v_emp, '2026-11-10')).shift_code;
  IF v_code IS DISTINCT FROM 'general' THEN
    RAISE EXCEPTION 't105_calendar failed: with no assignment shift_for returned %, expected general', v_code;
  END IF;

  -- Office assignment -> the office shift.
  INSERT INTO hr.office_shift_assignments (office_id, shift_id, effective_from)
  VALUES (v_br_a, v_s_off, '2026-01-01');
  v_code := (hr.shift_for(v_emp, '2026-11-10')).shift_code;
  IF v_code IS DISTINCT FROM 't105_office' THEN
    RAISE EXCEPTION 't105_calendar failed: with an office assignment shift_for returned %, expected t105_office', v_code;
  END IF;

  -- Employee override wins over the office shift.
  INSERT INTO hr.employee_shift_overrides (employee_id, shift_id, effective_from, reason)
  VALUES (v_emp, v_s_emp, '2026-11-01', 'T105 override');
  v_code := (hr.shift_for(v_emp, '2026-11-10')).shift_code;
  IF v_code IS DISTINCT FROM 't105_employee' THEN
    RAISE EXCEPTION 't105_calendar failed: with an override shift_for returned %, expected t105_employee', v_code;
  END IF;

  -- An overlapping office shift row fails.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.office_shift_assignments (office_id, shift_id, effective_from)
    VALUES (v_br_a, v_s_emp, '2026-06-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't105_calendar failed: an overlapping office shift row was accepted';
  ELSIF v_state <> '23P01' OR v_con IS DISTINCT FROM 'office_shift_assignments_no_overlap' THEN
    RAISE EXCEPTION 't105_calendar failed: overlap expected 23P01 on office_shift_assignments_no_overlap, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- A zone holiday applies to its branch only.
  INSERT INTO hr.holidays (holiday_date, name_en, holiday_kind, office_id)
  VALUES ('2026-11-11', 'T105 Zone A Holiday', 'special', v_zone_a);
  IF NOT hr.is_holiday(v_br_a, '2026-11-11') THEN
    RAISE EXCEPTION 't105_calendar failed: the zone A holiday does not apply to branch A';
  END IF;
  IF hr.is_holiday(v_br_b, '2026-11-11') THEN
    RAISE EXCEPTION 't105_calendar failed: the zone A holiday applies to branch B of another zone';
  END IF;

  -- Weekly off.
  IF NOT hr.is_weekly_off('2026-11-13') THEN
    RAISE EXCEPTION 't105_calendar failed: Friday 2026-11-13 is not a weekly off';
  END IF;
  IF hr.is_weekly_off('2026-11-10') THEN
    RAISE EXCEPTION 't105_calendar failed: Tuesday 2026-11-10 is a weekly off';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't105_calendar failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't105_calendar failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t105_calendar
