-- 120_sample_loans.sql
-- SAMPLE employee loans. Development data only.
--
-- Every step goes through the normal maker-checker rules: sample_hr_maker applies,
-- creates and disburses; sample_hr_checker (super_admin) sanctions. sample_hr_maker gets
-- the payroll_officer role (loans permissions) for all offices if earlier sample files
-- have not given it already.
-- The seeded loan types require a confirmed employee, and the sample employees from
-- 105_sample_employees.sql have no confirmation date: this file sets confirmation_date =
-- joining_date + 1 year on the sample employees it uses, only where it is empty.
--   * Motorcycle loan Tk 1,00,000 in 50 installments and house building loan
--     Tk 5,00,000 in 100 installments: sanctioned, disbursed on the 5th of the month
--     five months ago, monthly interest posted and a cash repayment of one installment
--     on the 10th of every month that has ended since.
--   * Computer loan Tk 3,000 in 3 installments, disbursed at the same time, repaid in
--     full (the last repayment, dated today, clears the balance and closes the loan).
--   * One submitted application for an 'other' loan, not yet decided.
-- Employees are the first active sample employees (by employee_no) with a pay fixation,
-- whose retirement month comes after the loan's last installment month, and who have no
-- loan application of that type yet.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105, 107, 108 and 112.
-- Safe to run more than once: an employee who already has an application of the type is
-- not used again, interest posting is idempotent, and a monthly repayment with the same
-- reference is not recorded twice.

BEGIN;

INSERT INTO hr.user_roles (user_id, role_id, scope_kind, valid_from)
SELECT u.id, r.id, 'all_offices', '2000-01-01'
  FROM hr.app_users u CROSS JOIN hr.roles r
 WHERE u.username = 'sample_hr_maker'
   AND r.role_code = 'payroll_officer'
   AND NOT EXISTS (SELECT 1 FROM hr.user_roles ur
                    WHERE ur.user_id = u.id AND ur.role_id = r.id AND ur.scope_kind = 'all_offices');

DO $$
DECLARE
  v_maker    uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker  uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_disb     date := (date_trunc('month', current_date) - interval '5 months')::date + 4;   -- the 5th
  v_first    date := (date_trunc('month', current_date) - interval '4 months')::date;       -- next month
  v_applied  date := (date_trunc('month', current_date) - interval '6 months')::date + 9;   -- the 10th
  v_type     hr.loan_types%ROWTYPE;
  v_emp      uuid;
  v_app      uuid;
  v_loan     uuid;
  v_loan_no  text;
  v_inst     bigint;
  v_month    date;
  v_ref      text;
  v_bal      bigint;
  r          record;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL THEN
    RAISE EXCEPTION '120_sample_loans: sample users are missing (run the seeds, 105, 107 and 108 first)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.loan_types WHERE loan_type_code = 'motorcycle') THEN
    RAISE EXCEPTION '120_sample_loans: loan types are missing (run seed/020_loans.sql first)';
  END IF;

  FOR r IN
    SELECT * FROM (VALUES
      ('motorcycle',     10000000::bigint,  50::smallint, 'loan'),
      ('house_building', 50000000::bigint, 100::smallint, 'loan'),
      ('computer',          300000::bigint,   3::smallint, 'closed'),
      ('other',           5000000::bigint,  24::smallint, 'application')
    ) AS t (type_code, amount, installments, outcome)
  LOOP
    SELECT * INTO v_type FROM hr.loan_types WHERE loan_type_code = r.type_code;
    CONTINUE WHEN v_type.id IS NULL;
    -- Already made on an earlier run?
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.loan_applications a JOIN hr.employees e ON e.id = a.employee_id
                           WHERE e.is_sample AND a.loan_type_id = v_type.id);

    SELECT e.id INTO v_emp
      FROM hr.employees e JOIN hr.employment_statuses s ON s.id = e.current_status_id
     WHERE e.is_sample AND s.status_kind = 'active'
       AND e.current_designation_id IS NOT NULL
       AND (hr.pay_on(e.id, v_applied)).basic_poisha IS NOT NULL
       AND e.joining_date + 365 <= v_applied
       AND date_trunc('month', e.retirement_date)::date
           > (v_first + make_interval(months => r.installments - 1))::date
       AND NOT EXISTS (SELECT 1 FROM hr.loan_applications a WHERE a.employee_id = e.id)
     ORDER BY e.employee_no
     LIMIT 1;
    IF v_emp IS NULL THEN
      RAISE NOTICE '120_sample_loans: no suitable sample employee for a % loan; skipped', r.type_code;
      CONTINUE;
    END IF;

    BEGIN
      UPDATE hr.employees SET confirmation_date = joining_date + 365
       WHERE id = v_emp AND confirmation_date IS NULL;

      PERFORM set_config('app.user_id', v_maker::text, true);
      INSERT INTO hr.loan_applications (employee_id, loan_type_id, applied_on, requested_amount_poisha,
                                        requested_installments, others_text)
      VALUES (v_emp, v_type.id, v_applied, r.amount, r.installments, 'SAMPLE')
      RETURNING id INTO v_app;
      CONTINUE WHEN r.outcome = 'application';

      INSERT INTO hr.loans (application_id, sanction_date, sanctioned_amount_poisha, installments,
                            first_installment_month, others_text)
      VALUES (v_app, v_applied + 10, r.amount, r.installments, v_first, 'SAMPLE')
      RETURNING id, loan_no, installment_poisha INTO v_loan, v_loan_no, v_inst;
      PERFORM set_config('app.user_id', v_checker::text, true);
      UPDATE hr.loans SET status = 'sanctioned' WHERE id = v_loan;
      PERFORM set_config('app.user_id', v_maker::text, true);
      UPDATE hr.loans SET status = 'disbursed', disbursed_on = v_disb WHERE id = v_loan;
    EXCEPTION WHEN OTHERS THEN
      RAISE NOTICE '120_sample_loans: % loan skipped: %', r.type_code, SQLERRM;
    END;
  END LOOP;

  -- Monthly interest and one installment repaid in every month that has ended -------------
  PERFORM set_config('app.user_id', v_maker::text, true);
  FOR v_month IN
    SELECT g.m::date
      FROM generate_series(v_first, (date_trunc('month', current_date) - interval '1 month')::date,
                           interval '1 month') AS g (m)
  LOOP
    PERFORM hr.post_loan_interest(v_month);
    FOR r IN
      SELECT l.id, l.loan_no, l.installment_poisha
        FROM hr.loans l JOIN hr.employees e ON e.id = l.employee_id
       WHERE e.is_sample AND l.status = 'disbursed' AND l.others_text = 'SAMPLE'
         AND l.first_installment_month <= v_month
       ORDER BY l.loan_no
    LOOP
      v_ref := 'SAMPLE-' || r.loan_no || '-' || to_char(v_month, 'YYYYMM');
      CONTINUE WHEN EXISTS (SELECT 1 FROM hr.loan_ledger g WHERE g.loan_id = r.id AND g.reference = v_ref);
      v_bal := hr.loan_balance(r.id, v_month + 9);
      CONTINUE WHEN v_bal <= 0;
      PERFORM hr.record_loan_repayment(r.id, v_month + 9, least(r.installment_poisha, v_bal), 'cash', v_ref);
    END LOOP;
  END LOOP;

  -- The computer loan is repaid in full today, which closes it --------------------------
  FOR r IN
    SELECT l.id, l.loan_no
      FROM hr.loans l
      JOIN hr.loan_types t ON t.id = l.loan_type_id
      JOIN hr.employees e  ON e.id = l.employee_id
     WHERE e.is_sample AND t.loan_type_code = 'computer' AND l.status = 'disbursed' AND l.others_text = 'SAMPLE'
  LOOP
    v_bal := hr.loan_balance(r.id, 'infinity'::date);
    IF v_bal > 0 THEN
      PERFORM hr.record_loan_repayment(r.id, current_date, v_bal, 'cash', 'SAMPLE-' || r.loan_no || '-FINAL');
    END IF;
  END LOOP;
END
$$;

COMMIT;
