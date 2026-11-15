-- t188_postings: an October 2026 officers run with two officers on basic 5441000, PF
-- rate 1000 bps:
--   P has a bank account, a disbursed computer loan of 300000 in 3 installments
--     (installment 100000) with a cash repayment of 250000 (balance 50000), an approved
--     medical claim of 500000 marked paid_via 'payroll', and an issued reward of 200000;
--   H has no bank account and an issued reward of 150000.
-- The run gives P: LOAN_COMPUTER 50000 (the balance, smaller than the installment),
-- MEDICAL_CLAIM 500000, REWARD 200000, PF_EMP 544100, WELFARE 10000; H is held with
-- 'no bank account'. After a second user finalises it:
--   * P's PF account has one 'contribution' credit of 544100 dated 2026-10-31 with
--     office_id = the branch; H's has none;
--   * P's loan has one 'repayment' credit of 50000, source 'payroll', reference = run_no,
--     and the loan is 'closed';
--   * the welfare fund has one 'contribution' credit of 10000 dated 2026-10-31 whose
--     remarks contain the run_no (P only);
--   * P's claim is 'paid', paid_via 'payroll', paid_on 2026-10-31, payment_ref = run_no;
--   * hr.reward_payments has P's reward with this run and nothing for H's reward.
-- Needs the seed db/seed/021_payroll.sql, the loan types from db/seed/020_loans.sql and
-- step 16 (hr.medical_claims, hr.achievements and the seeded claim type
-- 'outdoor_treatment' with its eligibility rule).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't188_postings';
SET LOCAL app.enc_key    = 't188-dummy-key-not-a-real-secret';

DO $$
DECLARE
  v_sa       uuid;
  v_maker    uuid;
  v_medchk   uuid;
  v_role     uuid;
  v_role2    uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_branch   uuid;
  v_scale    uuid;
  v_grade    uuid;
  v_payroll  uuid;
  v_cycle    uuid;
  v_cal      uuid;
  v_run      uuid;
  v_run_no   text;
  v_ep       uuid;
  v_eh       uuid;
  v_acc_p    uuid;
  v_acc_h    uuid;
  v_id       uuid;
  v_fix      uuid;
  v_acc      uuid;
  v_app      uuid;
  v_loan     uuid;
  v_claim    uuid;
  v_ach_p    uuid;
  v_ach_h    uuid;
  v_re_p     record;                      -- a hr.pay_run_employees row
  v_re_h     record;                      -- a hr.pay_run_employees row
  v_amount   bigint;
  v_count    integer;
  v_text     text;
  v_claim_r  record;
  r          record;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't188_postings failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL THEN
    RAISE EXCEPTION 't188_postings failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;
  IF to_regclass('hr.medical_claims') IS NULL OR to_regclass('hr.achievements') IS NULL THEN
    RAISE EXCEPTION 't188_postings failed: step 16 (hr.medical_claims, hr.achievements) is not applied';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T188-HO', 'T188 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T188-DV', 'T188 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T188-ZN', 'T188 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T188-BR', 'T188 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: payroll_runs, pay_fixation, provident_fund, loans, medical_claims and rewards.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t188_maker', 'T188 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true), ('pay_fixation', true, false), ('provident_fund', true, false),
                 ('loans', true, true), ('medical_claims', true, false), ('rewards', true, false),
                 ('employee_records', false, false)) AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t188_maker', 'T188 Maker', '$argon2id$t188m') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');
  -- Medical checker: medical_claims view/edit.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t188_medchk', 'T188 Medical checker') RETURNING id INTO v_role2;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_edit)
  SELECT v_role2, res.id, true, res.resource_code = 'medical_claims'
    FROM hr.resources res WHERE res.resource_code IN ('medical_claims', 'employee_records');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t188_medchk', 'T188 Medical checker', '$argon2id$t188c') RETURNING id INTO v_medchk;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_medchk, v_role2, 'all_offices');

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t188_scale', 'T188 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);

  -- Employees P (bank account) and H (none), each with a PF account at 1000 bps.
  FOR r IN SELECT * FROM (VALUES ('P', 1), ('H', 2)) AS t (tag, n) ORDER BY n LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id, confirmation_date)
    VALUES ('T188-' || r.tag, '188' || r.n, '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch, '2011-01-01')
    RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2010-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF r.tag = 'P' THEN
      PERFORM hr.set_bank_account(v_id, 'Rajshahi Krishi Unnayan Bank', 'T188 Branch', '1880000000001', NULL, '2010-01-01');
    END IF;
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    VALUES (v_id, v_grade, 1, 5441000, 'initial', '2010-01-01') RETURNING id INTO v_fix;
    INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
    VALUES (v_id, r.tag, '2010-01-01', v_branch) RETURNING id INTO v_acc;
    INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from) VALUES (v_acc, 1000, '2010-01-01');
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
    IF r.tag = 'P' THEN v_ep := v_id; v_acc_p := v_acc; ELSE v_eh := v_id; v_acc_h := v_acc; END IF;
  END LOOP;

  -- P's computer loan: 300000 in 3, disbursed 2026-08-01, first installment September;
  -- a cash repayment of 250000 leaves 50000.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.loan_applications (employee_id, loan_type_id, applied_on, requested_amount_poisha,
                                    requested_installments)
  SELECT v_ep, t.id, '2026-07-01', 300000, 3 FROM hr.loan_types t WHERE t.loan_type_code = 'computer'
  RETURNING id INTO v_app;
  INSERT INTO hr.loans (application_id, employee_id, loan_type_id, sanction_date, sanctioned_amount_poisha,
                        installments, first_installment_month)
  SELECT v_app, v_ep, a.loan_type_id, '2026-07-15', 300000, 3, '2026-09-01'
    FROM hr.loan_applications a WHERE a.id = v_app
  RETURNING id INTO v_loan;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.loans SET status = 'sanctioned' WHERE id = v_loan;
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.loans SET status = 'disbursed', disbursed_on = '2026-08-01' WHERE id = v_loan;
  PERFORM hr.record_loan_repayment(v_loan, '2026-09-10', 250000, 'cash', 'T188 cash');
  IF hr.loan_balance(v_loan, 'infinity'::date) <> 50000 THEN
    RAISE EXCEPTION 't188_postings failed: loan balance before the run is %, expected 50000',
      hr.loan_balance(v_loan, 'infinity'::date);
  END IF;

  -- P's medical claim: submitted by the maker, checked by the medical checker, approved
  -- by superadmin, then marked for payment through payroll.
  INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name, treatment_from,
                                 treatment_to, claimed_amount_poisha)
  SELECT v_ep, t.id, 'self', 'T188 P', '2026-09-01', '2026-09-02', 500000
    FROM hr.medical_claim_types t WHERE t.claim_type_code = 'outdoor_treatment'
  RETURNING id INTO v_claim;
  PERFORM set_config('app.user_id', v_medchk::text, true);
  UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_claim;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.medical_claims SET status = 'approved' WHERE id = v_claim;
  UPDATE hr.medical_claims SET paid_via = 'payroll' WHERE id = v_claim;

  -- Rewards for P and H, issued by superadmin.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.achievements (employee_id, achievement_kind, subject, achievement_date, reward_amount_poisha)
  VALUES (v_ep, 'reward', 'T188 reward P', '2026-09-15', 200000) RETURNING id INTO v_ach_p;
  INSERT INTO hr.achievements (employee_id, achievement_kind, subject, achievement_date, reward_amount_poisha)
  VALUES (v_eh, 'reward', 'T188 reward H', '2026-09-15', 150000) RETURNING id INTO v_ach_h;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.achievements SET status = 'issued' WHERE id IN (v_ach_p, v_ach_h);

  -- October run.
  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t188_monthly', 'normal', 'T188 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-10', '2026-10-01', '2026-10-31', '2026-10-31') RETURNING id INTO v_cal;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id, run_no INTO v_run, v_run_no;
  PERFORM hr.calculate_pay_run(v_run);

  SELECT * INTO v_re_p FROM hr.pay_run_employees WHERE run_id = v_run AND employee_id = v_ep;
  SELECT * INTO v_re_h FROM hr.pay_run_employees WHERE run_id = v_run AND employee_id = v_eh;
  IF v_re_p.id IS NULL OR v_re_h.id IS NULL THEN
    RAISE EXCEPTION 't188_postings failed: P or H is missing from the run';
  END IF;
  IF v_re_p.held OR NOT v_re_h.held OR v_re_h.hold_reason NOT LIKE '%no bank account%' THEN
    RAISE EXCEPTION 't188_postings failed: P held %, H held % with reason %, expected false, true ''no bank account''',
      v_re_p.held, v_re_h.held, v_re_h.hold_reason;
  END IF;
  FOR r IN SELECT * FROM (VALUES ('LOAN_COMPUTER', 50000::bigint), ('MEDICAL_CLAIM', 500000),
                                 ('REWARD', 200000), ('PF_EMP', 544100), ('WELFARE', 10000)) AS t (code, expected)
  LOOP
    v_amount := NULL;
    SELECT l.amount_poisha INTO v_amount
      FROM hr.pay_run_lines l JOIN hr.pay_components c ON c.id = l.component_id
     WHERE l.run_employee_id = v_re_p.id AND c.component_code = r.code;
    IF v_amount IS DISTINCT FROM r.expected THEN
      RAISE EXCEPTION 't188_postings failed: P''s % line = %, expected %', r.code, v_amount, r.expected;
    END IF;
  END LOOP;

  -- Finalise (a second user).
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;

  -- PF contribution.
  SELECT count(*) INTO v_count FROM hr.pf_ledger l
   WHERE l.account_id = v_acc_p AND l.entry_kind = 'contribution' AND l.entry_side = 'credit'
     AND l.amount_poisha = 544100 AND l.entry_date = '2026-10-31' AND l.office_id = v_branch;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't188_postings failed: P has % PF contribution credits of 544100 on 2026-10-31, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pf_ledger l WHERE l.account_id = v_acc_h AND l.entry_kind = 'contribution';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't188_postings failed: held H got % PF contribution credit(s)', v_count;
  END IF;

  -- Loan repayment.
  SELECT count(*) INTO v_count FROM hr.loan_ledger l
   WHERE l.loan_id = v_loan AND l.entry_kind = 'repayment' AND l.source = 'payroll'
     AND l.reference = v_run_no AND l.amount_poisha = 50000;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't188_postings failed: % payroll repayment(s) of 50000 with reference %, expected 1', v_count, v_run_no;
  END IF;
  SELECT status INTO v_text FROM hr.loans WHERE id = v_loan;
  IF v_text <> 'closed' THEN
    RAISE EXCEPTION 't188_postings failed: the loan is % after its balance was repaid, expected closed', v_text;
  END IF;

  -- Welfare contribution (P only).
  SELECT count(*) INTO v_count FROM hr.welfare_fund_ledger w
   WHERE w.entry_kind = 'contribution' AND w.entry_side = 'credit' AND w.remarks LIKE '%' || v_run_no || '%';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't188_postings failed: % welfare contribution credit(s) for %, expected 1 (P only)', v_count, v_run_no;
  END IF;
  SELECT count(*) INTO v_count FROM hr.welfare_fund_ledger w
   WHERE w.entry_kind = 'contribution' AND w.remarks LIKE '%' || v_run_no || '%'
     AND w.amount_poisha = 10000 AND w.entry_date = '2026-10-31';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't188_postings failed: the welfare credit is not 10000 on 2026-10-31';
  END IF;

  -- Medical claim paid.
  SELECT status, paid_via, paid_on, payment_ref INTO v_claim_r FROM hr.medical_claims WHERE id = v_claim;
  IF v_claim_r.status <> 'paid' OR v_claim_r.paid_via <> 'payroll' OR v_claim_r.paid_on <> DATE '2026-10-31'
     OR v_claim_r.payment_ref IS DISTINCT FROM v_run_no THEN
    RAISE EXCEPTION 't188_postings failed: claim status % paid_via % paid_on % payment_ref %, expected paid payroll 2026-10-31 %',
      v_claim_r.status, v_claim_r.paid_via, v_claim_r.paid_on, v_claim_r.payment_ref, v_run_no;
  END IF;

  -- Reward payments.
  SELECT count(*) INTO v_count FROM hr.reward_payments rp WHERE rp.achievement_id = v_ach_p AND rp.run_id = v_run;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't188_postings failed: % reward payment(s) for P in this run, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.reward_payments rp WHERE rp.achievement_id = v_ach_h;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't188_postings failed: held H''s reward was recorded as paid';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't188_postings failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't188_postings failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t188_postings
