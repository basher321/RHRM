-- t157_advance_flow: a refundable advance of 300000 in 3 installments: the maker
-- cannot approve it (23514 "creator cannot approve"); a second user approves it
-- (approved_by set, installment_poisha 100000); disbursement on 2025-01-01 writes an
-- 'advance' debit of 300000; the posted 2025-JJ chart recovers 200000 (recovered 200000,
-- still disbursed) and the posted 2025-JD chart recovers 100000, which closes it; a
-- non_refundable advance of 50000 closes on disbursement and has its 'advance' debit.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't157_advance_flow';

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
  v_emp     uuid;
  v_scale   uuid;
  v_grade   uuid;
  v_fix     uuid;
  v_acc     uuid;
  v_adv     uuid;
  v_non     uuid;
  v_chart   uuid;
  v_row     hr.pf_advances%ROWTYPE;
  v_count   integer;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't157_advance_flow failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T157-HO', 'T157 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T157-DV', 'T157 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T157-ZN', 'T157 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T157-BR', 'T157 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: view/create/edit/approve on provident_fund (so the maker-checker rule, not a
  -- missing permission, is what stops the maker), view/create on pay_fixation, view on
  -- employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t157_maker', 'T157 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records',
         r.resource_code = 'provident_fund', r.resource_code = 'provident_fund'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'provident_fund', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t157_maker', 'T157 Maker', '$argon2id$t157') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T157-1', '1571', '1980-01-01', 'ssc', 'male', '2005-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2005-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2005-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Basic 1000000 (a test scale with one step).
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t157_scale', 'T157 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 1000000, 1000000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 1000000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- Account, rate 1000 bps, opening 10000000 on 2024-12-31.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_emp, 'F', '2005-01-01', v_branch) RETURNING id INTO v_acc;
  INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from) VALUES (v_acc, 1000, '2005-01-01');
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
  VALUES (v_acc, '2024-12-31', 'opening', 'credit', 10000000, 'T157 opening');

  -- Refundable advance: the maker cannot approve; a second user does.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_advances (account_id, advance_kind, applied_on, purpose, requested_poisha,
                              approved_poisha, installments)
  VALUES (v_acc, 'refundable', '2024-12-15', 'T157 refundable', 300000, 300000, 3) RETURNING id INTO v_adv;
  v_state := NULL;
  BEGIN
    UPDATE hr.pf_advances SET status = 'approved' WHERE id = v_adv;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't157_advance_flow failed: the maker approved their own advance';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%creator cannot approve%' THEN
    RAISE EXCEPTION 't157_advance_flow failed: maker approval expected 23514 "creator cannot approve", got %: %',
      v_state, v_msg;
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_advances SET status = 'approved' WHERE id = v_adv;
  SELECT * INTO v_row FROM hr.pf_advances WHERE id = v_adv;
  IF v_row.status <> 'approved' OR v_row.approved_by IS DISTINCT FROM v_sa OR v_row.installment_poisha <> 100000
     OR v_row.eligible_poisha IS NULL THEN
    RAISE EXCEPTION 't157_advance_flow failed: after approval status % approved_by % installment % eligible %',
      v_row.status, v_row.approved_by, v_row.installment_poisha, v_row.eligible_poisha;
  END IF;

  -- Disbursement writes the 'advance' debit.
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.pf_advances SET status = 'disbursed', disbursed_on = '2025-01-01' WHERE id = v_adv;
  SELECT count(*) INTO v_count FROM hr.pf_ledger l
   WHERE l.advance_id = v_adv AND l.entry_kind = 'advance' AND l.entry_side = 'debit'
     AND l.amount_poisha = 300000 AND l.entry_date = '2025-01-01';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't157_advance_flow failed: disbursement wrote % advance debits of 300000, expected 1', v_count;
  END IF;

  -- 2025-JJ chart recovers 200000.
  INSERT INTO hr.pf_charts (office_id, half_key) VALUES (v_branch, '2025-JJ') RETURNING id INTO v_chart;
  INSERT INTO hr.pf_chart_lines (chart_id, account_id, months, basic_poisha, rate_bps, current_poisha,
                                 advance_recovery_poisha, advance_id)
  VALUES (v_chart, v_acc, 6, 1000000, 1000, 600000, 200000, v_adv);
  UPDATE hr.pf_charts SET status = 'submitted' WHERE id = v_chart;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_charts SET status = 'posted' WHERE id = v_chart;
  SELECT * INTO v_row FROM hr.pf_advances WHERE id = v_adv;
  IF v_row.recovered_poisha <> 200000 OR v_row.status <> 'disbursed' THEN
    RAISE EXCEPTION 't157_advance_flow failed: after 2025-JJ recovered % status %, expected 200000 disbursed',
      v_row.recovered_poisha, v_row.status;
  END IF;

  -- 2025-JD chart recovers the last 100000: the advance closes.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_charts (office_id, half_key) VALUES (v_branch, '2025-JD') RETURNING id INTO v_chart;
  INSERT INTO hr.pf_chart_lines (chart_id, account_id, months, basic_poisha, rate_bps, current_poisha,
                                 advance_recovery_poisha, advance_id)
  VALUES (v_chart, v_acc, 6, 1000000, 1000, 600000, 100000, v_adv);
  UPDATE hr.pf_charts SET status = 'submitted' WHERE id = v_chart;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_charts SET status = 'posted' WHERE id = v_chart;
  SELECT * INTO v_row FROM hr.pf_advances WHERE id = v_adv;
  IF v_row.recovered_poisha <> 300000 OR v_row.status <> 'closed' THEN
    RAISE EXCEPTION 't157_advance_flow failed: after 2025-JD recovered % status %, expected 300000 closed',
      v_row.recovered_poisha, v_row.status;
  END IF;

  -- A non_refundable advance closes on disbursement.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_advances (account_id, advance_kind, applied_on, purpose, requested_poisha, approved_poisha)
  VALUES (v_acc, 'non_refundable', '2026-01-10', 'T157 non-refundable', 50000, 50000) RETURNING id INTO v_non;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_advances SET status = 'approved' WHERE id = v_non;
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.pf_advances SET status = 'disbursed', disbursed_on = '2026-02-01' WHERE id = v_non;
  SELECT * INTO v_row FROM hr.pf_advances WHERE id = v_non;
  IF v_row.status <> 'closed' THEN
    RAISE EXCEPTION 't157_advance_flow failed: the non_refundable advance is % after disbursement, expected closed',
      v_row.status;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pf_ledger l
   WHERE l.advance_id = v_non AND l.entry_kind = 'advance' AND l.entry_side = 'debit'
     AND l.amount_poisha = 50000 AND l.entry_date = '2026-02-01';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't157_advance_flow failed: the non_refundable disbursement wrote % debits, expected 1', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't157_advance_flow failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't157_advance_flow failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t157_advance_flow
