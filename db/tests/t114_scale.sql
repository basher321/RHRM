-- t114_scale: 5,000 employees across 50 test branches (5 zones x 10 branches), each
-- with a biometric enrol ID and 2 punches on Tuesday 2026-11-10 (10,000 punches,
-- imported through hr.import_punches). hr.process_attendance for the test division on
-- that day must finish in under 5 s (the timing is printed as a NOTICE). Then one
-- employee gets punches for the rest of the week Sun 2026-11-08 to Sat 2026-11-14 and
-- hr.v_monthly_attendance for November 2026 must show for that employee:
--   Sun 09:00-17:00 present, Mon 09:30-17:00 late, Tue 09:01-17:01 present,
--   Wed no punch absent, Thu 09:00-12:00 half_day, Fri and Sat weekly_off
--   -> working_days 5, present 2, late 1, half_day 1, absent 1, weekly_off 2,
--      holiday 0, overtime 0, days_attended 4.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't114_scale';

DO $$
DECLARE
  v_sa       uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_branches uuid[] := '{}';
  v_id       uuid;
  v_officer  uuid;
  v_post     uuid;
  v_employed uuid;
  v_one      uuid;
  v_one_br   uuid;
  v_rows     jsonb;
  v_t0       timestamptz;
  v_ms       numeric;
  v_n        int;
  v_d        date;
  v_m        record;
  z          int;
  b          int;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't114_scale failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T114-HO', 'T114 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T114-DV', 'T114 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  FOR z IN 1..5 LOOP
    INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
    VALUES ('T114-Z' || z, 'T114 Zone ' || z, 'zone', v_div, v_dist) RETURNING id INTO v_zone;
    FOR b IN 1..10 LOOP
      INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
      VALUES ('T114-Z' || z || '-B' || b, 'T114 Branch ' || z || '-' || b, 'branch', v_zone, v_dist)
      RETURNING id INTO v_id;
      v_branches := v_branches || v_id;
    END LOOP;
  END LOOP;

  SELECT id INTO v_officer  FROM hr.designations WHERE desig_code = 'officer';
  SELECT id INTO v_post     FROM hr.posts WHERE post_code = 'second_officer';
  SELECT id INTO v_employed FROM hr.employment_statuses WHERE status_code = 'employed';

  -- 5,000 employees (joining at 22-26 years of age), postings, status and enrol IDs.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  SELECT 'T114-' || lpad(g::text, 5, '0'), '1140',
         make_date(1975 + (g % 20), 1 + (g % 12), 1 + (g % 28)), 'ssc',
         CASE WHEN g % 3 = 0 THEN 'female' ELSE 'male' END,
         make_date(1975 + (g % 20) + 22 + (g % 5), 1 + (g % 12), 1 + (g % 28)),
         v_branches[1 + (g % 50)]
    FROM generate_series(1, 5000) AS g;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT e.id, e.appointed_office_id, v_officer, v_post, 'appointment', e.joining_date
    FROM hr.employees e WHERE e.employee_no LIKE 'T114-%';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT e.id, v_employed, e.joining_date FROM hr.employees e WHERE e.employee_no LIKE 'T114-%';
  INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
  SELECT e.id, 'biometric', 'T114-ENR-' || right(e.employee_no, 5), '2026-01-01'
    FROM hr.employees e WHERE e.employee_no LIKE 'T114-%';

  -- 10,000 punches on Tuesday: in 09:00 + (g % 30) min, out 17:00 + (g % 90) min.
  SELECT jsonb_agg(x.j) INTO v_rows
    FROM (SELECT jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T114-ENR-' || lpad(g::text, 5, '0'),
                                    'punched_at', to_char(time '09:00' + make_interval(mins => g % 30), 'HH24:MI'))
                 AS j, g, 1 AS k
            FROM generate_series(1, 5000) AS g
          UNION ALL
          SELECT jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T114-ENR-' || lpad(g::text, 5, '0'),
                                    'punched_at', to_char(time '17:00' + make_interval(mins => g % 90), 'HH24:MI')),
                 g, 2
            FROM generate_series(1, 5000) AS g) x;
  -- Prefix the date and the Asia/Dhaka offset.
  SELECT jsonb_agg(jsonb_set(r.value, '{punched_at}', to_jsonb('2026-11-10 ' || (r.value ->> 'punched_at') || '+06')))
    INTO v_rows FROM jsonb_array_elements(v_rows) AS r;
  PERFORM hr.import_punches('t114', NULL, v_rows);

  -- Timed processing.
  v_t0 := clock_timestamp();
  v_n  := hr.process_attendance('2026-11-10', v_div);
  v_ms := round(extract(epoch FROM (clock_timestamp() - v_t0)) * 1000, 1);
  RAISE NOTICE 't114_scale: process_attendance for 5,000 employees took % ms (% rows)', v_ms, v_n;
  IF v_n <> 5000 THEN
    RAISE EXCEPTION 't114_scale failed: process_attendance wrote % rows, expected 5000', v_n;
  END IF;
  IF v_ms >= 5000 THEN
    RAISE EXCEPTION 't114_scale failed: process_attendance took % ms, limit 5000 ms', v_ms;
  END IF;

  -- One employee (T114-00001: Tuesday 09:01-17:01) across the week.
  SELECT id, appointed_office_id INTO v_one, v_one_br FROM hr.employees WHERE employee_no = 'T114-00001';
  PERFORM hr.import_punches('t114', NULL, jsonb_build_array(
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T114-ENR-00001', 'punched_at', '2026-11-08 09:00+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T114-ENR-00001', 'punched_at', '2026-11-08 17:00+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T114-ENR-00001', 'punched_at', '2026-11-09 09:30+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T114-ENR-00001', 'punched_at', '2026-11-09 17:00+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T114-ENR-00001', 'punched_at', '2026-11-12 09:00+06'),
    jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'T114-ENR-00001', 'punched_at', '2026-11-12 12:00+06')));
  FOR v_d IN SELECT g::date FROM generate_series(DATE '2026-11-08', DATE '2026-11-14', interval '1 day') AS g LOOP
    CONTINUE WHEN v_d = DATE '2026-11-10';            -- already processed
    PERFORM hr.process_attendance(v_d, v_one_br);
  END LOOP;

  SELECT * INTO v_m FROM hr.v_monthly_attendance m
   WHERE m.employee_id = v_one AND m.year = 2026 AND m.month = 11;
  IF v_m.employee_id IS NULL
     OR v_m.working_days <> 5 OR v_m.present <> 2 OR v_m.late <> 1 OR v_m.half_day <> 1 OR v_m.absent <> 1
     OR v_m.weekly_off <> 2 OR v_m.holiday <> 0 OR v_m.overtime_minutes <> 0 OR v_m.days_attended <> 4 THEN
    RAISE EXCEPTION 't114_scale failed: monthly row working % present % late % half % absent % weekly_off % holiday % overtime % attended %, expected 5 2 1 1 1 2 0 0 4',
      v_m.working_days, v_m.present, v_m.late, v_m.half_day, v_m.absent, v_m.weekly_off, v_m.holiday,
      v_m.overtime_minutes, v_m.days_attended;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't114_scale failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't114_scale failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t114_scale
