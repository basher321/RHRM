-- t154_interest: the spec example. Opening Tk 15,20,000 (152000000 poisha) on
-- 2010-06-30, Jul-Dec 2010 and Jan-Jun 2011 contributions of Tk 28,200 (2820000 each)
-- from posted charts; the FY 2010 run copies the rates 1300 / 920 / 277 and its line
-- gives interest 20097554 poisha (Tk 2,00,975.54). The maker cannot post the run
-- (23514 "creator cannot post"); a second user posts it, which writes exactly one
-- 'interest' credit of 20097554 dated 2011-06-30; a second run for FY 2010 fails (23505
-- on pf_interest_runs_fiscal_year_key).
-- FY 2010 is used so that other accounts in the database (e.g. sample data, whose
-- ledgers start much later) get zero interest and no ledger rows from this run.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't154_interest';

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
  v_chart   uuid;
  v_run     uuid;
  v_key     text;
  v_runrow  hr.pf_interest_runs%ROWTYPE;
  v_line    hr.pf_interest_lines%ROWTYPE;
  v_count   integer;
  v_amount  bigint;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't154_interest failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T154-HO', 'T154 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T154-DV', 'T154 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T154-ZN', 'T154 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T154-BR', 'T154 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: view/create/edit/approve on provident_fund (so the maker-checker rule, not a
  -- missing permission, is what stops the maker from posting); view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t154_maker', 'T154 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'provident_fund', r.resource_code = 'provident_fund',
         r.resource_code = 'provident_fund'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'provident_fund');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t154_maker', 'T154 Maker', '$argon2id$t154') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T154-1', '1541', '1980-01-01', 'ssc', 'male', '2005-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2005-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2005-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_emp, 'T', '2005-01-01', v_branch) RETURNING id INTO v_acc;
  INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from) VALUES (v_acc, 1000, '2005-01-01');

  -- Opening Tk 15,20,000 on 30 June 2010.
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
  VALUES (v_acc, '2010-06-30', 'opening', 'credit', 152000000, 'T154 opening');

  -- Charts 2010-JD and 2011-JJ: Tk 28,200 each (basic 4700000 x 1000 bps x 6 months).
  FOREACH v_key IN ARRAY ARRAY['2010-JD', '2011-JJ'] LOOP
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pf_charts (office_id, half_key) VALUES (v_branch, v_key) RETURNING id INTO v_chart;
    INSERT INTO hr.pf_chart_lines (chart_id, account_id, months, basic_poisha, rate_bps, current_poisha)
    VALUES (v_chart, v_acc, 6, 4700000, 1000, 2820000);
    UPDATE hr.pf_charts SET status = 'submitted' WHERE id = v_chart;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pf_charts SET status = 'posted' WHERE id = v_chart;
  END LOOP;

  -- FY 2010 run: rates copied from the parameters; the line gives 20097554.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_interest_runs (fiscal_year) VALUES (2010) RETURNING id INTO v_run;
  SELECT * INTO v_runrow FROM hr.pf_interest_runs WHERE id = v_run;
  IF v_runrow.balance_rate_bps <> 1300 OR v_runrow.jul_dec_rate_bps <> 920 OR v_runrow.jan_jun_rate_bps <> 277 THEN
    RAISE EXCEPTION 't154_interest failed: run rates are % / % / %, expected 1300 / 920 / 277',
      v_runrow.balance_rate_bps, v_runrow.jul_dec_rate_bps, v_runrow.jan_jun_rate_bps;
  END IF;
  PERFORM hr.calculate_pf_interest(v_run);
  SELECT * INTO v_line FROM hr.pf_interest_lines WHERE run_id = v_run AND account_id = v_acc;
  IF v_line.id IS NULL THEN
    RAISE EXCEPTION 't154_interest failed: the run has no line for the test account';
  END IF;
  IF v_line.opening_balance_poisha <> 152000000 OR v_line.jul_dec_subscription_poisha <> 2820000
     OR v_line.jan_jun_subscription_poisha <> 2820000 OR v_line.interest_poisha <> 20097554 THEN
    RAISE EXCEPTION 't154_interest failed: line opening % jul_dec % jan_jun % interest %, expected 152000000 2820000 2820000 20097554',
      v_line.opening_balance_poisha, v_line.jul_dec_subscription_poisha,
      v_line.jan_jun_subscription_poisha, v_line.interest_poisha;
  END IF;

  -- The maker cannot post.
  v_state := NULL;
  BEGIN
    UPDATE hr.pf_interest_runs SET status = 'posted' WHERE id = v_run;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't154_interest failed: the maker posted their own interest run';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%creator cannot post%' THEN
    RAISE EXCEPTION 't154_interest failed: maker posting expected 23514 "creator cannot post", got %: %', v_state, v_msg;
  END IF;

  -- A second user posts: one interest credit dated 30 June 2011.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_interest_runs SET status = 'posted' WHERE id = v_run;
  SELECT count(*), max(amount_poisha) INTO v_count, v_amount
    FROM hr.pf_ledger l
   WHERE l.account_id = v_acc AND l.entry_kind = 'interest';
  IF v_count <> 1 OR v_amount <> 20097554 THEN
    RAISE EXCEPTION 't154_interest failed: % interest credits (amount %), expected 1 of 20097554', v_count, v_amount;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.pf_ledger l
                  WHERE l.account_id = v_acc AND l.entry_kind = 'interest' AND l.entry_side = 'credit'
                    AND l.entry_date = '2011-06-30' AND l.interest_line_id = v_line.id) THEN
    RAISE EXCEPTION 't154_interest failed: the interest credit is not dated 2011-06-30 or not linked to its line';
  END IF;

  -- A second run for FY 2010 fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.pf_interest_runs (fiscal_year) VALUES (2010);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't154_interest failed: a second run for FY 2010 was accepted';
  ELSIF v_state <> '23505' OR v_con IS DISTINCT FROM 'pf_interest_runs_fiscal_year_key' THEN
    RAISE EXCEPTION 't154_interest failed: second run expected 23505 on pf_interest_runs_fiscal_year_key, got % on %: %',
      v_state, v_con, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't154_interest failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't154_interest failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t154_interest
