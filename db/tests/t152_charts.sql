-- t152_charts: a chart line computes total_poisha = current + arrear (3050000) and
-- grand_total_poisha = current + arrear + recovery (3150000); the maker cannot post
-- their own chart (23514); a second user posts the 2026-JJ chart, which writes
-- 'contribution' 3000000, 'arrear' 50000 and 'advance_recovery' 100000 credits dated
-- 2026-06-30 for the chart office, and raises the advance's recovered_poisha to 100000;
-- posting the chart again fails (23514 "is posted"); a line for an employee whose PRL
-- starts 2026-03-15 is accepted for 3 months and fails for 4 (23514 "PRL start
-- date"); posting a chart for the current half-year fails (23514 "can be posted only
-- after the half-year ends").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't152_charts';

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
  v_chart   uuid;
  v_chart2  uuid;
  v_line    uuid;
  v_total   bigint;
  v_grand   bigint;
  v_rec     bigint;
  v_count   integer;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't152_charts failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T152-HO', 'T152 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T152-DV', 'T152 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T152-ZN', 'T152 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T152-BR', 'T152 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: view/create/edit/approve on provident_fund, view/create on pay_fixation,
  -- view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t152_maker', 'T152 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records',
         r2.resource_code = 'provident_fund', r2.resource_code = 'provident_fund'
    FROM hr.resources r2 WHERE r2.resource_code IN ('employee_records', 'provident_fund', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t152_maker', 'T152 Maker', '$argon2id$t152') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- E1 born 1980; E2 born 1967-03-15 (PRL starts 2026-03-15).
  FOR r IN SELECT * FROM (VALUES (1, DATE '1980-01-01'), (2, DATE '1967-03-15')) AS t (n, dob) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T152-' || r.n, '152' || r.n, r.dob, 'ssc', 'male', '2005-01-01', v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2005-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2005-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF r.n = 1 THEN v_e1 := v_id; ELSE v_e2 := v_id; END IF;
  END LOOP;
  IF (SELECT prl_start_date FROM hr.employees WHERE id = v_e2) <> DATE '2026-03-15' THEN
    RAISE EXCEPTION 't152_charts failed: E2 prl_start_date is %, expected 2026-03-15 (retirement_age_years changed?)',
      (SELECT prl_start_date FROM hr.employees WHERE id = v_e2);
  END IF;

  -- E1 basic 5000000 (a test scale with one step), needed for the advance.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t152_scale', 'T152 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 5000000, 5000000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_e1, v_grade, 1, 5000000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- Accounts with rate 1000 bps from 2020-01-01; E1 opening 10000000 on 2025-12-31.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_e1, 'A', '2020-01-01', v_branch) RETURNING id INTO v_acc1;
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_e2, 'B', '2020-01-01', v_branch) RETURNING id INTO v_acc2;
  INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from)
  VALUES (v_acc1, 1000, '2020-01-01'), (v_acc2, 1000, '2020-01-01');
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
  VALUES (v_acc1, '2025-12-31', 'opening', 'credit', 10000000, 'T152 opening');

  -- A refundable advance of 1000000 for E1, disbursed 2026-01-01.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_advances (account_id, advance_kind, applied_on, purpose, requested_poisha,
                              approved_poisha, installments)
  VALUES (v_acc1, 'refundable', '2025-12-15', 'T152 advance', 1000000, 1000000, 10) RETURNING id INTO v_adv;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_advances SET status = 'approved' WHERE id = v_adv;
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.pf_advances SET status = 'disbursed', disbursed_on = '2026-01-01' WHERE id = v_adv;

  -- Chart 2026-JJ: E1 6 months, current 3000000, arrear 50000, recovery 100000.
  INSERT INTO hr.pf_charts (office_id, half_key) VALUES (v_branch, '2026-JJ') RETURNING id INTO v_chart;
  INSERT INTO hr.pf_chart_lines (chart_id, account_id, months, basic_poisha, rate_bps, current_poisha,
                                 arrear_poisha, advance_recovery_poisha, advance_id)
  VALUES (v_chart, v_acc1, 6, 5000000, 1000, 3000000, 50000, 100000, v_adv)
  RETURNING id, total_poisha, grand_total_poisha INTO v_line, v_total, v_grand;
  IF v_total <> 3050000 OR v_grand <> 3150000 THEN
    RAISE EXCEPTION 't152_charts failed: totals are % and %, expected 3050000 and 3150000', v_total, v_grand;
  END IF;

  -- E2: 4 months reach April 2026, after the PRL start (2026-03-15) -> fails; 3 months work.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.pf_chart_lines (chart_id, account_id, months, basic_poisha, rate_bps, current_poisha)
    VALUES (v_chart, v_acc2, 4, 3000000, 1000, 1200000);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't152_charts failed: a line covering months after the PRL start was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%PRL start date%' THEN
    RAISE EXCEPTION 't152_charts failed: line after PRL expected 23514 "PRL start date", got %: %', v_state, v_msg;
  END IF;
  INSERT INTO hr.pf_chart_lines (chart_id, account_id, months, basic_poisha, rate_bps, current_poisha)
  VALUES (v_chart, v_acc2, 3, 3000000, 1000, 900000);

  UPDATE hr.pf_charts SET status = 'submitted' WHERE id = v_chart;

  -- The maker cannot post their own chart.
  v_state := NULL;
  BEGIN
    UPDATE hr.pf_charts SET status = 'posted' WHERE id = v_chart;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't152_charts failed: the maker posted their own chart';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%creator cannot post%' THEN
    RAISE EXCEPTION 't152_charts failed: maker posting expected 23514 "creator cannot post", got %: %', v_state, v_msg;
  END IF;

  -- A second user posts: the three credits on 2026-06-30 for the branch.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_charts SET status = 'posted' WHERE id = v_chart;
  SELECT count(*) INTO v_count
    FROM hr.pf_ledger l
   WHERE l.chart_line_id = v_line AND l.entry_side = 'credit' AND l.entry_date = '2026-06-30'
     AND l.office_id = v_branch AND l.half_key = '2026-JJ'
     AND ((l.entry_kind = 'contribution'     AND l.amount_poisha = 3000000)
       OR (l.entry_kind = 'arrear'           AND l.amount_poisha = 50000)
       OR (l.entry_kind = 'advance_recovery' AND l.amount_poisha = 100000 AND l.advance_id = v_adv));
  IF v_count <> 3 THEN
    RAISE EXCEPTION 't152_charts failed: posting wrote % of the 3 expected credits for E1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pf_ledger l WHERE l.chart_line_id = v_line;
  IF v_count <> 3 THEN
    RAISE EXCEPTION 't152_charts failed: E1''s line has % ledger rows, expected 3', v_count;
  END IF;
  SELECT recovered_poisha INTO v_rec FROM hr.pf_advances WHERE id = v_adv;
  IF v_rec <> 100000 THEN
    RAISE EXCEPTION 't152_charts failed: advance recovered_poisha is %, expected 100000', v_rec;
  END IF;

  -- Posting twice fails.
  v_state := NULL;
  BEGIN
    UPDATE hr.pf_charts SET status = 'posted' WHERE id = v_chart;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't152_charts failed: a posted chart was posted again';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%is posted; it can no longer change%' THEN
    RAISE EXCEPTION 't152_charts failed: second posting expected 23514 "is posted", got %: %', v_state, v_msg;
  END IF;

  -- A chart for the current half-year cannot be posted yet.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_charts (office_id, half_key) VALUES (v_branch, hr.pf_half_key(current_date))
  RETURNING id INTO v_chart2;
  UPDATE hr.pf_charts SET status = 'submitted' WHERE id = v_chart2;
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.pf_charts SET status = 'posted' WHERE id = v_chart2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't152_charts failed: a chart for the current half-year was posted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%can be posted only after the half-year ends%' THEN
    RAISE EXCEPTION 't152_charts failed: early posting expected 23514 "can be posted only after the half-year ends", got %: %',
      v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't152_charts failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't152_charts failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t152_charts
