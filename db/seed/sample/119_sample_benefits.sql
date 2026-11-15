-- 119_sample_benefits.sql
-- SAMPLE superannuation and welfare data for the sample employees. Development data only.
--
-- Every step goes through the normal maker-checker rules: sample_hr_maker creates,
-- sample_hr_checker (super_admin) approves / issues. sample_hr_maker gets the
-- payroll_officer role (superannuation and welfare_fund permissions) for all offices if
-- 118_sample_pf.sql has not given it already.
--   * PRL sanctions for sample employees whose current status is 'prl', despatched one
--     month before their PRL start; issuing creates their approved PRL leave.
--   * Retirement case: the first sample employee on PRL whose retirement date has passed
--     and who has 25+ years of service gets an issued 'retired' separation (effective the
--     day after the retirement date) and an approved retirement case.
--   * Family pension case: the first active sample employee among SMP-E-001..030 (they
--     have verified gratuity and pension nominees) with 26+ years of service gets an
--     issued 'deceased' separation (death 31 days ago) and an approved death_in_service
--     case.
--   * Welfare: an opening fund balance, SSC scholarships for daughters of SMP-E-001 and
--     SMP-E-002 (approved; the first one paid), and a 3-month monthly donation for the
--     deceased employee's spouse, with the months up to the current one generated and
--     paid.
-- Retirement cases read hr.observation_persons (step 17); while it does not exist both
-- cases are skipped with a notice. Any item that cannot be made from the sample data is
-- skipped with a notice naming the reason.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105, 107, 108, 111, 112 and 114.
-- Safe to run more than once: an existing sanction, case, separation, scholarship
-- (employee, beneficiary, scheme, exam year), donation or monthly row is skipped.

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
  v_maker     uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_has_obs   boolean := to_regclass('hr.observation_persons') IS NOT NULL;
  v_emp       hr.employees%ROWTYPE;
  v_dead      hr.employees%ROWTYPE;
  v_id        uuid;
  v_sep       uuid;
  v_case      uuid;
  v_app       uuid;
  v_scheme    uuid;
  v_death     date;
  v_from      date;
  v_month     date;
  v_spouse    text;
  r           record;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL THEN
    RAISE EXCEPTION '119_sample_benefits: sample users are missing (run the seeds, 105, 107 and 108 first)';
  END IF;
  BEGIN
    PERFORM hr.param('pension_commutation_bps');
  EXCEPTION WHEN no_data_found THEN
    RAISE EXCEPTION '119_sample_benefits: parameters are missing (run seed/019_superannuation_welfare.sql first)';
  END;

  -- PRL sanctions -------------------------------------------------------------------
  FOR r IN
    SELECT e.id, e.employee_no, e.prl_start_date, e.retirement_date
      FROM hr.employees e JOIN hr.employment_statuses s ON s.id = e.current_status_id
     WHERE e.is_sample AND s.status_code = 'prl'
       AND NOT EXISTS (SELECT 1 FROM hr.prl_sanctions p WHERE p.employee_id = e.id)
     ORDER BY e.employee_no
  LOOP
    BEGIN
      PERFORM set_config('app.user_id', v_maker::text, true);
      INSERT INTO hr.prl_sanctions (employee_id, despatch_date, prl_from, prl_to)
      VALUES (r.id, (r.prl_start_date - interval '1 month')::date, r.prl_start_date, r.retirement_date)
      RETURNING id INTO v_id;
      PERFORM set_config('app.user_id', v_checker::text, true);
      UPDATE hr.prl_sanctions SET status = 'issued' WHERE id = v_id;
    EXCEPTION WHEN OTHERS THEN
      RAISE NOTICE '119_sample_benefits: PRL sanction for % skipped: %', r.employee_no, SQLERRM;
    END;
  END LOOP;

  -- Retirement case -----------------------------------------------------------------
  IF NOT v_has_obs THEN
    RAISE NOTICE '119_sample_benefits: hr.observation_persons (step 17) does not exist; the sample retirement case is skipped';
  ELSIF NOT EXISTS (SELECT 1 FROM hr.retirement_cases c JOIN hr.employees e ON e.id = c.employee_id
                     WHERE e.is_sample AND c.case_kind = 'retirement') THEN
    SELECT e.* INTO v_emp
      FROM hr.employees e JOIN hr.employment_statuses s ON s.id = e.current_status_id
     WHERE e.is_sample AND s.status_code = 'prl'
       AND e.retirement_date < current_date
       AND e.joining_date <= (e.retirement_date - interval '25 years')::date
       AND (hr.pay_on(e.id, e.retirement_date)).basic_poisha IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM hr.separations x WHERE x.employee_id = e.id AND x.status = 'issued')
     ORDER BY e.employee_no
     LIMIT 1;
    IF v_emp.id IS NULL THEN
      RAISE NOTICE '119_sample_benefits: no sample employee on PRL with a past retirement date and 25+ years; the retirement case is skipped';
    ELSE
      BEGIN
        PERFORM set_config('app.user_id', v_maker::text, true);
        INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, reason, comments)
        VALUES (v_emp.retirement_date, v_emp.id, 'retired', v_emp.retirement_date + 1,
                'SAMPLE: retirement', 'SAMPLE')
        RETURNING id INTO v_sep;
        PERFORM set_config('app.user_id', v_checker::text, true);
        UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
        PERFORM set_config('app.user_id', v_maker::text, true);
        v_case := hr.propose_retirement_case(v_emp.id, 'retirement',
                                             COALESCE(v_emp.current_office_id, v_emp.appointed_office_id));
        PERFORM set_config('app.user_id', v_checker::text, true);
        UPDATE hr.retirement_cases SET status = 'approved' WHERE id = v_case;
      EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE '119_sample_benefits: retirement case for % skipped: %', v_emp.employee_no, SQLERRM;
      END;
    END IF;
  END IF;

  -- Death in service (separation, family case) ----------------------------------------
  SELECT e.* INTO v_dead
    FROM hr.employees e JOIN hr.separations x ON x.employee_id = e.id
   WHERE e.is_sample AND x.status = 'issued' AND x.separation_kind = 'deceased'
     AND x.reason = 'SAMPLE: death in service'
   LIMIT 1;
  IF v_dead.id IS NULL THEN
    v_death := current_date - 31;
    SELECT e.* INTO v_emp
      FROM hr.employees e JOIN hr.employment_statuses s ON s.id = e.current_status_id
     WHERE e.is_sample AND s.status_kind = 'active'
       AND e.employee_no BETWEEN 'SMP-E-001' AND 'SMP-E-030'
       AND e.joining_date <= (v_death - interval '26 years')::date
       AND (hr.pay_on(e.id, v_death)).basic_poisha IS NOT NULL
       AND NOT EXISTS (SELECT 1 FROM hr.separations x WHERE x.employee_id = e.id AND x.status = 'issued')
       AND NOT EXISTS (SELECT 1 FROM hr.retirement_cases c WHERE c.employee_id = e.id)
     ORDER BY e.employee_no
     LIMIT 1;
    IF v_emp.id IS NULL THEN
      RAISE NOTICE '119_sample_benefits: no active sample employee (SMP-E-001..030) with 26+ years; the family case and monthly donation are skipped';
    ELSE
      BEGIN
        PERFORM set_config('app.user_id', v_maker::text, true);
        INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, date_of_death,
                                    reason, comments)
        VALUES (v_death + 3, v_emp.id, 'deceased', v_death, v_death, 'SAMPLE: death in service', 'SAMPLE')
        RETURNING id INTO v_sep;
        PERFORM set_config('app.user_id', v_checker::text, true);
        UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
        v_dead := v_emp;
      EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE '119_sample_benefits: death in service for % skipped: %', v_emp.employee_no, SQLERRM;
      END;
    END IF;
  END IF;

  IF v_dead.id IS NOT NULL THEN
    SELECT x.date_of_death INTO v_death
      FROM hr.separations x
     WHERE x.employee_id = v_dead.id AND x.status = 'issued' AND x.separation_kind = 'deceased';

    IF NOT v_has_obs THEN
      RAISE NOTICE '119_sample_benefits: hr.observation_persons (step 17) does not exist; the sample family pension case is skipped';
    ELSIF NOT EXISTS (SELECT 1 FROM hr.retirement_cases c WHERE c.employee_id = v_dead.id) THEN
      BEGIN
        PERFORM set_config('app.user_id', v_maker::text, true);
        v_case := hr.propose_retirement_case(v_dead.id, 'death_in_service',
                                             COALESCE(v_dead.current_office_id, v_dead.appointed_office_id));
        PERFORM set_config('app.user_id', v_checker::text, true);
        UPDATE hr.retirement_cases SET status = 'approved' WHERE id = v_case;
      EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE '119_sample_benefits: family pension case for % skipped: %', v_dead.employee_no, SQLERRM;
      END;
    END IF;
  END IF;

  -- Welfare fund opening ----------------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.welfare_fund_ledger l WHERE l.entry_kind = 'opening') THEN
    PERFORM set_config('app.user_id', v_checker::text, true);
    INSERT INTO hr.welfare_fund_ledger (entry_date, entry_kind, entry_side, amount_poisha, remarks)
    VALUES ('2025-07-01', 'opening', 'credit', 100000000, 'SAMPLE: opening balance');
  END IF;

  -- Scholarships ------------------------------------------------------------------------
  SELECT id INTO v_scheme FROM hr.welfare_schemes WHERE scheme_code = 'scholarship_ssc';
  FOR r IN SELECT * FROM (VALUES ('SMP-E-001', 1), ('SMP-E-002', 2)) AS t (employee_no, n) ORDER BY n LOOP
    SELECT * INTO v_emp FROM hr.employees WHERE employee_no = r.employee_no;
    CONTINUE WHEN v_emp.id IS NULL OR v_scheme IS NULL;
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.welfare_applications a
                           WHERE a.employee_id = v_emp.id AND a.scheme_id = v_scheme
                             AND a.beneficiary_name = 'Sample Daughter of ' || r.employee_no
                             AND a.exam_year = 2025);
    BEGIN
      PERFORM set_config('app.user_id', v_maker::text, true);
      INSERT INTO hr.welfare_applications (employee_id, scheme_id, beneficiary_name, beneficiary_relation,
                                           exam_year, gpa_x100, institution, amount_poisha)
      VALUES (v_emp.id, v_scheme, 'Sample Daughter of ' || r.employee_no, 'daughter',
              2025, 500, 'Sample High School', 500000)
      RETURNING id INTO v_app;
      PERFORM set_config('app.user_id', v_checker::text, true);
      UPDATE hr.welfare_applications SET status = 'approved' WHERE id = v_app;
      IF r.n = 1 THEN
        PERFORM set_config('app.user_id', v_maker::text, true);
        UPDATE hr.welfare_applications
           SET status = 'paid', paid_on = current_date, payment_ref = 'SAMPLE-WF-SCH-001'
         WHERE id = v_app;
      END IF;
    EXCEPTION WHEN OTHERS THEN
      RAISE NOTICE '119_sample_benefits: scholarship for % skipped: %', r.employee_no, SQLERRM;
    END;
  END LOOP;

  -- Monthly donation for the deceased employee's spouse ------------------------------
  IF v_dead.id IS NOT NULL THEN
    SELECT id INTO v_scheme FROM hr.welfare_schemes WHERE scheme_code = 'monthly_death_in_service';
    SELECT a.id INTO v_app FROM hr.welfare_applications a
     WHERE a.employee_id = v_dead.id AND a.scheme_id = v_scheme;
    v_from := (date_trunc('month', v_death) + interval '1 month')::date;
    BEGIN
      IF v_app IS NULL AND v_scheme IS NOT NULL THEN
        SELECT n.name_en INTO v_spouse
          FROM hr.current_nominees(v_dead.id, 'pension', v_death) n
         ORDER BY n.sort_order, n.id LIMIT 1;
        PERFORM set_config('app.user_id', v_maker::text, true);
        INSERT INTO hr.welfare_applications (employee_id, scheme_id, beneficiary_name, beneficiary_relation,
                                             event_date, amount_poisha, month_from, month_to)
        VALUES (v_dead.id, v_scheme, coalesce(v_spouse, 'Sample Spouse of ' || v_dead.employee_no), 'spouse',
                v_death, 300000, v_from, (v_from + interval '2 months')::date)
        RETURNING id INTO v_app;
        PERFORM set_config('app.user_id', v_checker::text, true);
        UPDATE hr.welfare_applications SET status = 'approved' WHERE id = v_app;
      END IF;
      IF v_app IS NOT NULL THEN
        PERFORM set_config('app.user_id', v_maker::text, true);
        FOR v_month IN
          SELECT g.m::date
            FROM generate_series(v_from, least((v_from + interval '2 months')::date,
                                               date_trunc('month', current_date)::date),
                                 interval '1 month') AS g (m)
        LOOP
          PERFORM hr.generate_welfare_monthly(v_month);
          UPDATE hr.welfare_monthly_payments
             SET paid_on = least(v_month + 9, current_date),
                 payment_ref = 'SAMPLE-WF-MON-' || to_char(v_month, 'YYYYMM')
           WHERE application_id = v_app AND pay_month = v_month AND paid_on IS NULL;
        END LOOP;
      END IF;
    EXCEPTION WHEN OTHERS THEN
      RAISE NOTICE '119_sample_benefits: monthly donation for % skipped: %', v_dead.employee_no, SQLERRM;
    END;
  END IF;
END
$$;

COMMIT;
