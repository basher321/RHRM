-- t155_balancing: one account at one branch with an opening of 10000000 on 2010-06-30,
-- posted charts of 600000 for 2010-JD and 2011-JJ, and the FY 2010 interest run posted
-- (interest = (10000000 x 1300 + 600000 x 920 + 600000 x 277) / 10000 = 1371820).
-- v_pf_balancing_register, for that branch and alphabet, shows
--   2010-JD: previous 10000000, contribution 600000, advance 0, debit 0, credit 600000,
--            final 10600000, interest 0;
--   2011-JJ: previous 10600000, contribution 600000, advance 0, debit 0, credit 1971820,
--            final 12571820, interest 1371820.
-- FY 2010 is used so that other accounts in the database get no interest rows.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't155_balancing';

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
  v_acc     uuid;
  v_index   text;
  v_chart   uuid;
  v_run     uuid;
  v_key     text;
  v_row     record;
  v_count   integer;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't155_balancing failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T155-HO', 'T155 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T155-DV', 'T155 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T155-ZN', 'T155 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T155-BR', 'T155 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t155_maker', 'T155 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'provident_fund', r.resource_code = 'provident_fund'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'provident_fund');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t155_maker', 'T155 Maker', '$argon2id$t155') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T155-1', '1551', '1980-01-01', 'ssc', 'male', '2005-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2005-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2005-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id, folio_no)
  VALUES (v_emp, 'Q', '2005-01-01', v_branch, 'F-155') RETURNING id, index_no INTO v_acc, v_index;
  INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from) VALUES (v_acc, 1000, '2005-01-01');

  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
  VALUES (v_acc, '2010-06-30', 'opening', 'credit', 10000000, 'T155 opening');

  FOREACH v_key IN ARRAY ARRAY['2010-JD', '2011-JJ'] LOOP
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pf_charts (office_id, half_key) VALUES (v_branch, v_key) RETURNING id INTO v_chart;
    INSERT INTO hr.pf_chart_lines (chart_id, account_id, months, basic_poisha, rate_bps, current_poisha)
    VALUES (v_chart, v_acc, 6, 1000000, 1000, 600000);
    UPDATE hr.pf_charts SET status = 'submitted' WHERE id = v_chart;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pf_charts SET status = 'posted' WHERE id = v_chart;
  END LOOP;

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_interest_runs (fiscal_year) VALUES (2010) RETURNING id INTO v_run;
  PERFORM hr.calculate_pf_interest(v_run);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_interest_runs SET status = 'posted' WHERE id = v_run;

  -- 2010-JD row.
  SELECT count(*) INTO v_count
    FROM hr.v_pf_balancing_register b
   WHERE b.account_id = v_acc AND b.office_id = v_branch AND b.alphabet = 'Q';
  IF v_count <> 2 THEN
    RAISE EXCEPTION 't155_balancing failed: % register rows for the branch, expected 2 (2010-JD and 2011-JJ)', v_count;
  END IF;
  SELECT * INTO v_row FROM hr.v_pf_balancing_register b
   WHERE b.account_id = v_acc AND b.office_id = v_branch AND b.alphabet = 'Q' AND b.half_key = '2010-JD';
  IF v_row.index_no IS DISTINCT FROM v_index OR v_row.folio_no IS DISTINCT FROM 'F-155'
     OR v_row.previous_balance_poisha <> 10000000 OR v_row.contribution_poisha <> 600000
     OR v_row.advance_poisha <> 0 OR v_row.debit_poisha <> 0 OR v_row.credit_poisha <> 600000
     OR v_row.final_balance_poisha <> 10600000 OR v_row.interest_poisha <> 0 THEN
    RAISE EXCEPTION 't155_balancing failed: 2010-JD row index % folio % previous % contribution % advance % debit % credit % final % interest %',
      v_row.index_no, v_row.folio_no, v_row.previous_balance_poisha, v_row.contribution_poisha, v_row.advance_poisha,
      v_row.debit_poisha, v_row.credit_poisha, v_row.final_balance_poisha, v_row.interest_poisha;
  END IF;

  -- 2011-JJ row, with the interest.
  SELECT * INTO v_row FROM hr.v_pf_balancing_register b
   WHERE b.account_id = v_acc AND b.office_id = v_branch AND b.alphabet = 'Q' AND b.half_key = '2011-JJ';
  IF v_row.previous_balance_poisha IS DISTINCT FROM 10600000 OR v_row.contribution_poisha <> 600000
     OR v_row.advance_poisha <> 0 OR v_row.debit_poisha <> 0 OR v_row.credit_poisha <> 1971820
     OR v_row.final_balance_poisha <> 12571820 OR v_row.interest_poisha <> 1371820 THEN
    RAISE EXCEPTION 't155_balancing failed: 2011-JJ row previous % contribution % advance % debit % credit % final % interest %, expected 10600000 600000 0 0 1971820 12571820 1371820',
      v_row.previous_balance_poisha, v_row.contribution_poisha, v_row.advance_poisha,
      v_row.debit_poisha, v_row.credit_poisha, v_row.final_balance_poisha, v_row.interest_poisha;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't155_balancing failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't155_balancing failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t155_balancing
