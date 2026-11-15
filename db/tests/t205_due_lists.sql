-- t205_due_lists: with the seeded probation_months 12:
--   * T205-1 joined 2025-11-10 and has no confirmation date: it is in
--     hr.confirmation_due_list('2026-11-01') (due 2026-11-10) and not in the October list;
--     T205-2 joined 2025-10-15: in October's list, not November's; T205-3 joined
--     2025-11-20 but is already confirmed: in neither.
--   * Year wise retirement list: T205-4 (born 1968-03-05) appears exactly once, under the
--     year of the retirement date the system computed for it (2028 with the seeded 59-year
--     retirement age and 12 PRL months).
--   * Employee ageing report: T205-5 (born 1990-07-20) shows the age in whole years
--     today, computed here independently of the view.
-- Needs the seeds (probation_months, retirement_age_years, prl_months) and migration 023.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't205_due_lists';

DO $$
DECLARE
  v_sa       uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_branch   uuid;
  v_id       uuid;
  v_e1       uuid;
  v_e2       uuid;
  v_e3       uuid;
  v_e4       uuid;
  v_e5       uuid;
  v_ret      date;
  v_count    integer;
  v_year     integer;
  v_age      integer;
  v_expected integer;
  r          record;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't205_due_lists failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  IF hr.param('probation_months', '2026-11-01')::integer <> 12 THEN
    RAISE EXCEPTION 't205_due_lists failed: probation_months is %, expected the seeded 12',
      hr.param('probation_months', '2026-11-01');
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T205-HO', 'T205 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T205-DV', 'T205 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T205-ZN', 'T205 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T205-BR', 'T205 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  FOR r IN SELECT * FROM (VALUES
             (1, DATE '1995-01-01', DATE '2025-11-10', NULL::date),
             (2, DATE '1995-01-01', DATE '2025-10-15', NULL),
             (3, DATE '1995-01-01', DATE '2025-11-20', DATE '2026-11-01'),
             (4, DATE '1968-03-05', DATE '1995-01-01', DATE '1996-01-01'),
             (5, DATE '1990-07-20', DATE '2015-01-01', DATE '2016-01-01')) AS t (n, dob, joined, confirmed)
           ORDER BY n
  LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id, confirmation_date)
    VALUES ('T205-' || r.n, '205' || r.n, r.dob, 'ssc', 'male', r.joined, v_branch, r.confirmed) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', r.joined
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, r.joined FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    CASE r.n WHEN 1 THEN v_e1 := v_id; WHEN 2 THEN v_e2 := v_id; WHEN 3 THEN v_e3 := v_id;
             WHEN 4 THEN v_e4 := v_id; ELSE v_e5 := v_id; END CASE;
  END LOOP;

  -- Confirmation due lists.
  IF NOT EXISTS (SELECT 1 FROM hr.confirmation_due_list('2026-11-01') c
                  WHERE c.employee_id = v_e1 AND c.confirmation_due_on = DATE '2026-11-10') THEN
    RAISE EXCEPTION 't205_due_lists failed: T205-1 (joined 2025-11-10) is not due in November 2026 on 2026-11-10';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.confirmation_due_list('2026-10-01') c WHERE c.employee_id = v_e1) THEN
    RAISE EXCEPTION 't205_due_lists failed: T205-1 is listed as due in October 2026';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.confirmation_due_list('2026-10-01') c WHERE c.employee_id = v_e2)
     OR EXISTS (SELECT 1 FROM hr.confirmation_due_list('2026-11-01') c WHERE c.employee_id = v_e2) THEN
    RAISE EXCEPTION 't205_due_lists failed: T205-2 (joined 2025-10-15) is not due in October only';
  END IF;
  IF EXISTS (SELECT 1 FROM hr.confirmation_due_list('2026-11-01') c WHERE c.employee_id = v_e3) THEN
    RAISE EXCEPTION 't205_due_lists failed: the confirmed T205-3 is listed as due';
  END IF;

  -- Year wise retirement list.
  SELECT retirement_date INTO v_ret FROM hr.employees WHERE id = v_e4;
  IF extract(year FROM v_ret) <> 2028 THEN
    RAISE EXCEPTION 't205_due_lists failed: T205-4 (born 1968-03-05) retires on %, expected a date in 2028', v_ret;
  END IF;
  SELECT count(*), max(retirement_year) INTO v_count, v_year FROM hr.v_retirement_by_year WHERE employee_id = v_e4;
  IF v_count <> 1 OR v_year IS DISTINCT FROM 2028 THEN
    RAISE EXCEPTION 't205_due_lists failed: T205-4 appears % time(s) in the retirement list (year %), expected once in 2028',
      v_count, v_year;
  END IF;

  -- Ageing report: whole years today, computed independently.
  v_expected := extract(year FROM current_date)::integer - 1990
                - CASE WHEN (extract(month FROM current_date)::integer, extract(day FROM current_date)::integer) < (7, 20)
                       THEN 1 ELSE 0 END;
  SELECT a.age_years INTO v_age FROM hr.v_employee_ageing a WHERE a.employee_id = v_e5;
  IF v_age IS DISTINCT FROM v_expected THEN
    RAISE EXCEPTION 't205_due_lists failed: the ageing report shows T205-5 aged %, expected %', v_age, v_expected;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't205_due_lists failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't205_due_lists failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t205_due_lists
