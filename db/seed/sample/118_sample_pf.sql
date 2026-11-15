-- 118_sample_pf.sql
-- SAMPLE provident fund data for the sample employees. Development data only.
--
-- Every step goes through the normal maker-checker rules: sample_hr_maker creates,
-- sample_hr_checker (super_admin) approves / posts. This file gives sample_hr_maker the
-- payroll_officer role (create / edit on provident_fund) for all offices.
--   * Accounts: one per sample employee who joined before the oldest chart half-year,
--     alphabet = first letter of the current English name, contribution rate 1000 bps
--     from the opening date, and an 'opening' balance dated the day before that half.
--   * Charts: one per office for each of the last 3 half-years that have ended before
--     today, posted. Each line covers the months before the PRL start date; current =
--     basic x rate x months / 10000, rounded half up.
--   * Advance: one refundable advance for SMP-E-001, disbursed on the first day of the
--     second chart half-year; the later charts recover it in part.
--   * Interest: one posted run for the last fiscal year that has ended.
--   * Settlement: SMP-E-040 (resigned in 108_sample_service_events.sql) is settled and
--     paid. Skipped with a notice while hr.observation_persons (step 17) does not exist.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105, 107, 108, 111 and 112.
-- Safe to run more than once: an existing account, chart (office + half-year), advance,
-- interest run or settlement is skipped.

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
  v_maker       uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker     uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_emp         hr.employees%ROWTYPE;
  v_halves      text[] := ARRAY[]::text[];
  v_key         text;
  v_hs          date;
  v_he          date;
  v_first_start date;
  v_fy          smallint;
  v_open        date;
  v_name        text;
  v_alpha       text;
  v_office      uuid;
  v_acc         uuid;
  v_adv         uuid;
  v_elig        bigint;
  v_amt         bigint;
  v_rec         bigint;
  v_chart       uuid;
  v_last_office uuid;
  v_run         uuid;
  v_set         uuid;
  v_date        date;
  r             record;
  i             int;
  h             int;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL THEN
    RAISE EXCEPTION '118_sample_pf: sample users are missing (run the seeds, 105, 107 and 108 first)';
  END IF;
  BEGIN
    PERFORM hr.param('pf_interest_balance_bps');
  EXCEPTION WHEN no_data_found THEN
    RAISE EXCEPTION '118_sample_pf: PF parameters are missing (run seed/018_pf.sql first)';
  END;

  -- The last 3 half-years that have ended, oldest first ------------------------------
  v_key := hr.pf_half_key(current_date);
  FOR h IN 1..3 LOOP
    v_key    := hr.pf_half_key(lower(hr.pf_half_range(v_key)) - 1);
    v_halves := v_key || v_halves;
  END LOOP;
  v_first_start := lower(hr.pf_half_range(v_halves[1]));
  v_fy := hr.fiscal_year_of(current_date) - 1;          -- last fiscal year that has ended

  -- Accounts, rates and opening balances ----------------------------------------------
  FOR i IN 1..40 LOOP
    SELECT * INTO v_emp FROM hr.employees WHERE employee_no = 'SMP-E-' || lpad(i::text, 3, '0');
    CONTINUE WHEN NOT FOUND;
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.pf_accounts a WHERE a.employee_id = v_emp.id);
    v_open := greatest(v_emp.joining_date, DATE '2015-07-01');
    CONTINUE WHEN v_open >= v_first_start;

    v_name  := (hr.employee_name_on(v_emp.id, current_date)).name_en;
    v_alpha := upper(left(coalesce(v_name, 'X'), 1));
    IF v_alpha !~ '^[A-Z]$' THEN
      v_alpha := 'X';
    END IF;
    SELECT p.office_id INTO v_office
      FROM hr.employee_postings p
     WHERE p.employee_id = v_emp.id
     ORDER BY p.effective_from
     LIMIT 1;
    v_office := coalesce(v_office, v_emp.appointed_office_id);

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id, remarks)
    VALUES (v_emp.id, v_alpha, v_open, v_office, 'SAMPLE')
    RETURNING id INTO v_acc;
    INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from)
    VALUES (v_acc, 1000, v_open);

    PERFORM set_config('app.user_id', v_checker::text, true);
    INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
    VALUES (v_acc, v_first_start - 1, 'opening', 'credit', (100000 + i * 25000)::bigint * 100,
            'SAMPLE: opening balance');
  END LOOP;

  -- Charts for each half-year (the advance is made before the second one) -------------
  FOR h IN 1..3 LOOP
    v_key := v_halves[h];
    v_hs  := lower(hr.pf_half_range(v_key));
    v_he  := upper(hr.pf_half_range(v_key)) - 1;

    IF h = 2 THEN
      SELECT a.id, a.employee_id INTO v_acc, v_emp.id
        FROM hr.pf_accounts a JOIN hr.employees e ON e.id = a.employee_id
       WHERE e.employee_no = 'SMP-E-001' AND a.status = 'active';
      IF v_acc IS NOT NULL
         AND NOT EXISTS (SELECT 1 FROM hr.pf_advances x WHERE x.account_id = v_acc)
         AND (hr.pay_on(v_emp.id, current_date)).basic_poisha IS NOT NULL THEN
        v_elig := hr.pf_advance_eligible(v_acc, 'refundable', current_date);
        v_amt  := least(5000000, v_elig);                  -- Tk 50,000 or the eligible amount
        IF v_amt > 0 THEN
          PERFORM set_config('app.user_id', v_maker::text, true);
          INSERT INTO hr.pf_advances (account_id, advance_kind, applied_on, purpose, requested_poisha,
                                      approved_poisha, installments)
          VALUES (v_acc, 'refundable', v_hs - 10, 'SAMPLE: house repair', 5000000, v_amt, 24)
          RETURNING id INTO v_adv;
          PERFORM set_config('app.user_id', v_checker::text, true);
          UPDATE hr.pf_advances SET status = 'approved' WHERE id = v_adv;
          PERFORM set_config('app.user_id', v_maker::text, true);
          UPDATE hr.pf_advances SET status = 'disbursed', disbursed_on = v_hs WHERE id = v_adv;
        END IF;
      END IF;
    END IF;

    v_last_office := NULL;
    v_chart       := NULL;
    FOR r IN
      SELECT c.*
        FROM (SELECT a.id AS account_id,
                     p.office_id,
                     fx.basic_poisha AS basic,
                     rt.rate_bps,
                     (SELECT count(*)
                        FROM generate_series(0, 5) AS m
                       WHERE (v_hs + make_interval(months => m))::date < e.prl_start_date)::int AS months,
                     adv.id AS advance_id,
                     adv.installment_poisha,
                     adv.left_poisha
                FROM hr.pf_accounts a
                JOIN hr.employees e ON e.id = a.employee_id AND e.is_sample
                JOIN hr.employee_postings p
                  ON p.employee_id = e.id
                 AND p.effective_from <= v_he
                 AND (p.effective_to IS NULL OR v_he < p.effective_to)
                JOIN hr.pf_contribution_rates rt
                  ON rt.account_id = a.id
                 AND rt.effective_from <= v_hs
                 AND (rt.effective_to IS NULL OR v_hs < rt.effective_to)
               CROSS JOIN LATERAL (SELECT (hr.pay_on(e.id, v_hs)).basic_poisha) AS fx (basic_poisha)
                LEFT JOIN LATERAL (SELECT x.id, x.installment_poisha,
                                          x.approved_poisha - x.recovered_poisha AS left_poisha
                                     FROM hr.pf_advances x
                                    WHERE x.account_id = a.id
                                      AND x.status = 'disbursed'
                                      AND x.advance_kind IN ('refundable', 'refundable_medical_house')
                                      AND x.disbursed_on <= v_he
                                    ORDER BY x.disbursed_on
                                    LIMIT 1) adv ON true
               WHERE a.status = 'active'
                 AND fx.basic_poisha IS NOT NULL) c
       WHERE c.months > 0
       ORDER BY c.office_id, c.account_id
    LOOP
      IF v_last_office IS DISTINCT FROM r.office_id THEN
        IF v_chart IS NOT NULL THEN
          PERFORM set_config('app.user_id', v_maker::text, true);
          UPDATE hr.pf_charts SET status = 'submitted' WHERE id = v_chart;
          PERFORM set_config('app.user_id', v_checker::text, true);
          UPDATE hr.pf_charts SET status = 'posted' WHERE id = v_chart;
        END IF;
        v_last_office := r.office_id;
        v_chart       := NULL;
        IF NOT EXISTS (SELECT 1 FROM hr.pf_charts c WHERE c.office_id = r.office_id AND c.half_key = v_key) THEN
          PERFORM set_config('app.user_id', v_maker::text, true);
          INSERT INTO hr.pf_charts (office_id, half_key) VALUES (r.office_id, v_key)
          RETURNING id INTO v_chart;
        END IF;
      END IF;
      CONTINUE WHEN v_chart IS NULL;

      v_rec := CASE WHEN r.advance_id IS NULL THEN 0
                    ELSE least(r.installment_poisha * r.months, r.left_poisha) END;
      PERFORM set_config('app.user_id', v_maker::text, true);
      INSERT INTO hr.pf_chart_lines (chart_id, account_id, months, basic_poisha, rate_bps, current_poisha,
                                     advance_recovery_poisha, advance_id)
      VALUES (v_chart, r.account_id, r.months, r.basic, r.rate_bps,
              (2 * r.basic * r.rate_bps * r.months + 10000) / 20000,
              v_rec, CASE WHEN v_rec > 0 THEN r.advance_id END);
    END LOOP;
    IF v_chart IS NOT NULL THEN
      PERFORM set_config('app.user_id', v_maker::text, true);
      UPDATE hr.pf_charts SET status = 'submitted' WHERE id = v_chart;
      PERFORM set_config('app.user_id', v_checker::text, true);
      UPDATE hr.pf_charts SET status = 'posted' WHERE id = v_chart;
    END IF;
  END LOOP;

  -- Interest run for the last fiscal year that has ended ------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.pf_interest_runs WHERE fiscal_year = v_fy) THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pf_interest_runs (fiscal_year) VALUES (v_fy) RETURNING id INTO v_run;
    PERFORM hr.calculate_pf_interest(v_run);
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.pf_interest_runs SET status = 'posted' WHERE id = v_run;
  END IF;

  -- Final settlement for SMP-E-040 (resigned) ----------------------------------------
  IF to_regclass('hr.observation_persons') IS NULL THEN
    RAISE NOTICE '118_sample_pf: hr.observation_persons (step 17) does not exist; the sample final settlement is skipped';
  ELSE
    v_acc := NULL;
    SELECT a.id, greatest(s.effective_date,
                          (SELECT max(l.entry_date) FROM hr.pf_ledger l WHERE l.account_id = a.id))
      INTO v_acc, v_date
      FROM hr.pf_accounts a
      JOIN hr.employees e   ON e.id = a.employee_id
      JOIN hr.separations s ON s.employee_id = e.id AND s.status = 'issued'
     WHERE e.employee_no = 'SMP-E-040'
       AND a.status = 'active'
     LIMIT 1;
    IF v_acc IS NOT NULL AND v_date <= current_date
       AND NOT EXISTS (SELECT 1 FROM hr.pf_final_settlements s WHERE s.account_id = v_acc) THEN
      PERFORM set_config('app.user_id', v_maker::text, true);
      v_set := hr.propose_pf_final_settlement(v_acc, v_date);
      PERFORM set_config('app.user_id', v_checker::text, true);
      UPDATE hr.pf_final_settlements SET status = 'approved' WHERE id = v_set;
      PERFORM set_config('app.user_id', v_maker::text, true);
      UPDATE hr.pf_final_settlements
         SET status = 'paid', paid_on = v_date, payment_ref = 'SAMPLE-PF-SET-001'
       WHERE id = v_set;
    END IF;
  END IF;
END
$$;

COMMIT;
