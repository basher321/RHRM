-- t158_settlement: proposing a final settlement for an active employee fails (23514
-- "needs a separated employee"). For an employee who resigned on 2026-07-01, with
-- balance 9000000 on 2026-08-30 (opening 10000000 less a disbursed refundable advance
-- of 1000000, nothing recovered) and an audit liability of 500000 with 100000 recovered:
--   interest_to_date = round_half_up(9000000 x 1300 x 61 / (10000 x 365)) = 195534
--   net = 9000000 + 195534 - 1000000 - 400000 = 7795534
-- with reason 'resignation' and one payee (the employee, share 10000, 7795534).
-- Approval by a second user writes final_interest 195534, reversal 1400000 and
-- final_payment 7795534, leaves the balance at 0 and the account 'settled' on
-- 2026-08-30; a later ledger entry fails (23514 "is settled").
-- Needs step 17 (hr.audits, hr.audit_observations, hr.observation_persons).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't158_settlement';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_e1      uuid;
  v_e2      uuid;
  v_id      uuid;
  v_scale   uuid;
  v_grade   uuid;
  v_fix     uuid;
  v_acc1    uuid;
  v_acc2    uuid;
  v_adv     uuid;
  v_sep     uuid;
  v_audit   uuid;
  v_obs     uuid;
  v_set     uuid;
  v_row     hr.pf_final_settlements%ROWTYPE;
  v_acc     hr.pf_accounts%ROWTYPE;
  v_count   integer;
  v_amount  bigint;
  v_bal     bigint;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't158_settlement failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T158-HO', 'T158 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T158-DV', 'T158 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T158-ZN', 'T158 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T158-BR', 'T158 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: view/create/edit on provident_fund, view/create on pay_fixation and
  -- service_events, view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t158_maker', 'T158 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records', r2.resource_code = 'provident_fund'
    FROM hr.resources r2
   WHERE r2.resource_code IN ('employee_records', 'provident_fund', 'pay_fixation', 'service_events');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t158_maker', 'T158 Maker', '$argon2id$t158') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- E1 stays active; E2 resigns.
  FOR r IN SELECT * FROM (VALUES (1), (2)) AS t (n) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T158-' || r.n, '158' || r.n, '1980-01-01', 'ssc', 'male', '2005-01-01', v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
    VALUES (v_id, 'T158 Employee ' || r.n, 'T158 Father', 'T158 Mother', '2005-01-01');
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2005-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2005-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF r.n = 1 THEN v_e1 := v_id; ELSE v_e2 := v_id; END IF;
  END LOOP;

  -- E2 basic 1000000 (a test scale with one step), needed for the advance.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t158_scale', 'T158 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 1000000, 1000000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_e2, v_grade, 1, 1000000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- Accounts; E2 opening 10000000 on 2025-12-31.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_e1, 'S', '2005-01-01', v_branch) RETURNING id INTO v_acc1;
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_e2, 'S', '2005-01-01', v_branch) RETURNING id INTO v_acc2;
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
  VALUES (v_acc1, '2025-12-31', 'opening', 'credit', 5000000, 'T158 opening 1'),
         (v_acc2, '2025-12-31', 'opening', 'credit', 10000000, 'T158 opening 2');

  -- E2: refundable advance of 1000000 disbursed 2026-01-01, nothing recovered.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_advances (account_id, advance_kind, applied_on, purpose, requested_poisha,
                              approved_poisha, installments)
  VALUES (v_acc2, 'refundable', '2025-12-15', 'T158 advance', 1000000, 1000000, 10) RETURNING id INTO v_adv;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_advances SET status = 'approved' WHERE id = v_adv;
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.pf_advances SET status = 'disbursed', disbursed_on = '2026-01-01' WHERE id = v_adv;

  -- E2: audit liability 500000, 100000 recovered (outstanding 400000).
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to, report_received_on)
  VALUES ('special', v_branch, 'T158 Special Audit', '2025-01-01', '2025-12-31', '2026-02-01') RETURNING id INTO v_audit;
  INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                     concerned_office_id, title, description, irregularity_amount_poisha)
  VALUES (v_audit, 'audit_para', '1', 'icc', v_div, v_branch, 'T158 para 1', 'T158 shortage', 500000)
  RETURNING id INTO v_obs;
  INSERT INTO hr.observation_persons (observation_id, employee_id, person_role, liability_amount_poisha,
                                      liability_recovered_poisha)
  VALUES (v_obs, v_e2, 'responsible', 500000, 100000);

  -- E2 resigns from 2026-07-01.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, reason)
  VALUES ('2026-06-15', v_e2, 'resigned', '2026-07-01', 'T158 resignation') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;

  -- Proposing for the active employee fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    PERFORM hr.propose_pf_final_settlement(v_acc1, '2026-08-30');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't158_settlement failed: a settlement was proposed for an active employee';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%needs a separated employee%' THEN
    RAISE EXCEPTION 't158_settlement failed: active employee expected 23514 "needs a separated employee", got %: %',
      v_state, v_msg;
  END IF;

  -- Proposal for the resigned employee.
  v_set := hr.propose_pf_final_settlement(v_acc2, '2026-08-30');
  SELECT * INTO v_row FROM hr.pf_final_settlements WHERE id = v_set;
  IF v_row.status <> 'draft' OR v_row.reason <> 'resignation' OR v_row.payee_kind <> 'employee'
     OR v_row.balance_poisha <> 9000000 OR v_row.interest_to_date_poisha <> 195534
     OR v_row.outstanding_advance_poisha <> 1000000 OR v_row.liability_poisha <> 400000
     OR v_row.net_payable_poisha <> 7795534 THEN
    RAISE EXCEPTION 't158_settlement failed: proposal % % % balance % interest % advance % liability % net %, expected draft resignation employee 9000000 195534 1000000 400000 7795534',
      v_row.status, v_row.reason, v_row.payee_kind, v_row.balance_poisha, v_row.interest_to_date_poisha,
      v_row.outstanding_advance_poisha, v_row.liability_poisha, v_row.net_payable_poisha;
  END IF;
  IF v_row.net_payable_poisha <> v_row.balance_poisha + v_row.interest_to_date_poisha
                                 - v_row.outstanding_advance_poisha - v_row.liability_poisha THEN
    RAISE EXCEPTION 't158_settlement failed: net % is not balance + interest - advance - liability',
      v_row.net_payable_poisha;
  END IF;
  SELECT count(*), max(p.amount_poisha) INTO v_count, v_amount
    FROM hr.pf_settlement_payees p
   WHERE p.settlement_id = v_set AND p.nominee_id IS NULL AND p.share_bps = 10000
     AND p.payee_name = 'T158 Employee 2';
  IF v_count <> 1 OR v_amount <> 7795534
     OR (SELECT count(*) FROM hr.pf_settlement_payees p WHERE p.settlement_id = v_set) <> 1 THEN
    RAISE EXCEPTION 't158_settlement failed: payees are not one employee row of 7795534 (found %, amount %)',
      v_count, v_amount;
  END IF;

  -- A second user approves: balance 0, account settled.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_final_settlements SET status = 'approved' WHERE id = v_set;
  SELECT count(*) INTO v_count FROM hr.pf_ledger l
   WHERE l.settlement_id = v_set AND l.entry_date = '2026-08-30'
     AND ((l.entry_kind = 'final_interest' AND l.entry_side = 'credit' AND l.amount_poisha = 195534)
       OR (l.entry_kind = 'reversal'       AND l.entry_side = 'debit'  AND l.amount_poisha = 1400000)
       OR (l.entry_kind = 'final_payment'  AND l.entry_side = 'debit'  AND l.amount_poisha = 7795534));
  IF v_count <> 3 THEN
    RAISE EXCEPTION 't158_settlement failed: approval wrote % of the 3 expected ledger rows', v_count;
  END IF;
  v_bal := hr.pf_balance(v_acc2, 'infinity'::date);
  SELECT * INTO v_acc FROM hr.pf_accounts WHERE id = v_acc2;
  IF v_bal <> 0 OR v_acc.status <> 'settled' OR v_acc.settled_on IS DISTINCT FROM DATE '2026-08-30' THEN
    RAISE EXCEPTION 't158_settlement failed: after approval balance % status % settled_on %, expected 0 settled 2026-08-30',
      v_bal, v_acc.status, v_acc.settled_on;
  END IF;

  -- A later ledger entry fails.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
    VALUES (v_acc2, '2026-09-01', 'adjustment', 'credit', 100, 'T158 late entry');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't158_settlement failed: a ledger entry on a settled account was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%is settled%' THEN
    RAISE EXCEPTION 't158_settlement failed: entry on a settled account expected 23514 "is settled", got %: %',
      v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't158_settlement failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't158_settlement failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t158_settlement
