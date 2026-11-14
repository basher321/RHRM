-- 112_sample_pay.sql
-- SAMPLE issued pay fixations for every sample employee. Development data only.
--
-- Each fixation goes through the normal maker-checker path: sample_hr_maker
-- (hrd_officer: create on pay_fixation) proposes it, sample_hr_checker (super_admin:
-- approve) issues it. No batches are used, so the INC-<yyyy> batch codes stay free.
--   * Initial: grade = default grade of the designation of the employee's first
--     posting (no default grade: 9 for officers, 11 for staff), step 1, from the
--     joining date or 2015-07-01 (start of the 2015 pay scale) if later.
--   * Annual increments on 2024-07-01 and 2025-07-01 for every employee the increment
--     run (dry run) reports as 'increment' on that date.
--   * Promotion: pay fixed for the joined promotion order SMP-PR-001 (SMP-E-023).
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105, 107 and 108.
-- Safe to run more than once: an employee with a fixation gets no new initial one, the
-- increment dry run reports 'already_done', and a promotion with a fixation is skipped.

BEGIN;

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_emp     hr.employees%ROWTYPE;
  v_grade   smallint;
  v_id      uuid;
  v_date    date;
  v_promo   uuid;
  r         record;
  i         int;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL THEN
    RAISE EXCEPTION '112_sample_pay: sample users are missing (run the seeds, 105, 107 and 108 first)';
  END IF;
  BEGIN
    PERFORM hr.param('increment_month');
  EXCEPTION WHEN no_data_found THEN
    RAISE EXCEPTION '112_sample_pay: pay parameters are missing (run seed/012_pay_parameters.sql first)';
  END;

  -- Initial fixations -----------------------------------------------------------------
  FOR i IN 1..40 LOOP
    SELECT * INTO v_emp FROM hr.employees WHERE employee_no = 'SMP-E-' || lpad(i::text, 3, '0');
    CONTINUE WHEN NOT FOUND;
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.pay_fixations f
                           WHERE f.employee_id = v_emp.id AND f.status IN ('draft', 'issued'));

    SELECT COALESCE(d.default_grade_no, CASE WHEN d.staff_category = 'staff' THEN 11 ELSE 9 END)
      INTO v_grade
      FROM hr.employee_postings p
      JOIN hr.designations d ON d.id = p.designation_id
     WHERE p.employee_id = v_emp.id
     ORDER BY p.effective_from
     LIMIT 1;
    CONTINUE WHEN v_grade IS NULL;

    PERFORM set_config('app.user_id', v_maker::text, true);
    v_id := hr.propose_initial_fixation(v_emp.id, v_grade, 1::smallint,
                                        greatest(v_emp.joining_date, DATE '2015-07-01'));
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;
  END LOOP;

  -- Annual increments -----------------------------------------------------------------
  FOREACH v_date IN ARRAY ARRAY[DATE '2024-07-01', DATE '2025-07-01'] LOOP
    PERFORM set_config('app.user_id', v_maker::text, true);
    FOR r IN
      SELECT x.employee_id, x.to_step, x.to_basic_poisha, f.pay_grade_id, f.personal_pay_poisha
        FROM hr.run_annual_increments(v_date, true) x
        JOIN hr.employees e ON e.id = x.employee_id AND e.is_sample
        JOIN hr.pay_fixations f
          ON f.employee_id = x.employee_id AND f.status = 'issued'
         AND f.effective_from <= v_date - 1 AND (f.effective_to IS NULL OR v_date - 1 < f.effective_to)
       WHERE x.outcome = 'increment'
    LOOP
      PERFORM set_config('app.user_id', v_maker::text, true);
      INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, personal_pay_poisha,
                                    fixation_kind, effective_from)
      VALUES (r.employee_id, r.pay_grade_id, r.to_step, r.to_basic_poisha, r.personal_pay_poisha,
              'annual_increment', v_date)
      RETURNING id INTO v_id;
      PERFORM set_config('app.user_id', v_checker::text, true);
      UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;
    END LOOP;
  END LOOP;

  -- Promotion fixation (SMP-PR-001) ---------------------------------------------------
  SELECT po.id INTO v_promo FROM hr.promotion_orders po
   WHERE po.order_no = 'SMP-PR-001' AND po.status = 'joined';
  IF v_promo IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM hr.pay_fixations f
                      WHERE f.source_promotion_order_id = v_promo AND f.status IN ('draft', 'issued')) THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    v_id := hr.propose_promotion_fixation(v_promo);
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;
  END IF;
END
$$;

COMMIT;
