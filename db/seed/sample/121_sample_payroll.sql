-- 121_sample_payroll.sql
-- SAMPLE payroll data for development only.
--   * Monthly calendars 2026-09, 2026-10 and 2026-11 (pay date = last day).
--   * A bank account for every sample employee (SMP-E-*) without one, from the joining
--     date. The numbers are encrypted with a SAMPLE-ONLY key set in this script, not the
--     backend's key: the backend can show their last 4 digits but cannot decrypt them.
--   * One finalised officers run and one finalised staff run for October 2026 (all
--     offices): sample_hr_maker (payroll_officer) creates and calculates,
--     sample_hr_checker (super_admin) approves and finalises.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105, 107, 112 and the seed
-- db/seed/021_payroll.sql.
-- Safe to run more than once: calendars and accounts are skipped when they exist; a run
-- is created only when the payroll has no run for October 2026.

BEGIN;

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_cycle   uuid := (SELECT id FROM hr.pay_cycles WHERE cycle_code = 'monthly');
  v_cal_oct uuid;
  v_run     uuid;
  r         record;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL OR v_cycle IS NULL THEN
    RAISE EXCEPTION '121_sample_payroll: sample users or the payroll seed are missing (run the seeds and 105 first)';
  END IF;
  PERFORM set_config('app.user_id', v_maker::text, true);
  PERFORM set_config('app.enc_key', 'SAMPLE-ONLY-development-key-not-the-backend-key', true);

  -- Calendars --------------------------------------------------------------------------
  -- Only missing ones: the overlap trigger fires before ON CONFLICT could skip a row.
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  SELECT v_cycle, v.k, v.s, v.e, v.e
    FROM (VALUES ('2026-09', DATE '2026-09-01', DATE '2026-09-30'),
                 ('2026-10', DATE '2026-10-01', DATE '2026-10-31'),
                 ('2026-11', DATE '2026-11-01', DATE '2026-11-30')) AS v (k, s, e)
   WHERE NOT EXISTS (SELECT 1 FROM hr.pay_calendars c WHERE c.cycle_id = v_cycle AND c.period_key = v.k);
  SELECT id INTO v_cal_oct FROM hr.pay_calendars WHERE cycle_id = v_cycle AND period_key = '2026-10';

  -- Bank accounts -----------------------------------------------------------------------
  FOR r IN
    SELECT e.id, e.employee_no, e.joining_date
      FROM hr.employees e
     WHERE e.employee_no LIKE 'SMP-E-%'
       AND NOT EXISTS (SELECT 1 FROM hr.employee_bank_accounts b WHERE b.employee_id = e.id)
     ORDER BY e.employee_no
  LOOP
    PERFORM hr.set_bank_account(r.id, 'Rajshahi Krishi Unnayan Bank', 'Sample Branch',
                                '9900' || lpad(regexp_replace(r.employee_no, '\D', '', 'g'), 9, '0'),
                                NULL, r.joining_date);
  END LOOP;

  -- October 2026 runs ------------------------------------------------------------------
  FOR r IN SELECT p.id, p.payroll_code FROM hr.payrolls p WHERE p.payroll_code IN ('officers', 'staff') ORDER BY p.sort_order LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.pay_runs x WHERE x.payroll_id = r.id AND x.calendar_id = v_cal_oct);
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_runs (payroll_id, calendar_id) VALUES (r.id, v_cal_oct) RETURNING id INTO v_run;
    PERFORM hr.calculate_pay_run(v_run);
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
    UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;
  END LOOP;
END
$$;

COMMIT;
