-- t187_approval: the maker (who holds payroll_runs approve, so the maker-checker rule and
-- not a missing permission is what stops them) creates and calculates a November 2026
-- run. The maker approving it fails with 23514 'creator cannot approve'; superadmin
-- approves (approved_by, approved_at set). The maker finalising it fails with 23514
-- 'creator cannot approve'; superadmin finalises (finalised_by, finalised_at set).
-- Lines of the finalised run cannot change: an UPDATE by the maker changes no row
-- (rakub_app has no UPDATE policy on results) and every amount is unchanged; a DELETE
-- fails with 42501; hr.recalculate_components and a status change back to draft each
-- fail with 23514 mentioning 'finalised'.
-- Needs the seed db/seed/021_payroll.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't187_approval';
SET LOCAL app.enc_key    = 't187-dummy-key-not-a-real-secret';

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
  v_payroll uuid;
  v_cycle   uuid;
  v_cal     uuid;
  v_run     uuid;
  v_row     record;                       -- a hr.pay_runs row
  v_before  bigint;
  v_after   bigint;
  v_rows    integer;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't187_approval failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL THEN
    RAISE EXCEPTION 't187_approval failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T187-HO', 'T187 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T187-DV', 'T187 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T187-ZN', 'T187 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T187-BR', 'T187 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t187_maker', 'T187 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, res.id, true, p.c, p.e, p.a
    FROM hr.resources res
    JOIN (VALUES ('payroll_runs', true, true, true), ('pay_fixation', true, false, false),
                 ('employee_records', false, false, false)) AS p (code, c, e, a) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t187_maker', 'T187 Maker', '$argon2id$t187') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T187-1', '1871', '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t187_scale', 'T187 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2010-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
  PERFORM hr.set_bank_account(v_emp, 'Rajshahi Krishi Unnayan Bank', 'T187 Branch', '1870000000001', NULL, '2010-01-01');

  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t187_monthly', 'normal', 'T187 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-11', '2026-11-01', '2026-11-30', '2026-11-30') RETURNING id INTO v_cal;

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_div) RETURNING id INTO v_run;
  PERFORM hr.calculate_pay_run(v_run);

  -- The maker cannot approve.
  v_state := NULL;
  BEGIN
    UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't187_approval failed: the maker approved their own run';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%creator cannot approve%' THEN
    RAISE EXCEPTION 't187_approval failed: maker approval expected 23514 "creator cannot approve", got %: %',
      v_state, v_msg;
  END IF;

  -- A checker approves.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'approved' WHERE id = v_run;
  SELECT * INTO v_row FROM hr.pay_runs WHERE id = v_run;
  IF v_row.status <> 'approved' OR v_row.approved_by IS DISTINCT FROM v_sa OR v_row.approved_at IS NULL THEN
    RAISE EXCEPTION 't187_approval failed: after approval status % approved_by % approved_at %',
      v_row.status, v_row.approved_by, v_row.approved_at;
  END IF;

  -- The maker cannot finalise.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't187_approval failed: the maker finalised their own run';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%creator cannot approve%' THEN
    RAISE EXCEPTION 't187_approval failed: maker finalisation expected 23514 "creator cannot approve", got %: %',
      v_state, v_msg;
  END IF;

  -- A checker finalises.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_runs SET status = 'finalised' WHERE id = v_run;
  SELECT * INTO v_row FROM hr.pay_runs WHERE id = v_run;
  IF v_row.status <> 'finalised' OR v_row.finalised_by IS DISTINCT FROM v_sa OR v_row.finalised_at IS NULL THEN
    RAISE EXCEPTION 't187_approval failed: after finalisation status % finalised_by % finalised_at %',
      v_row.status, v_row.finalised_by, v_row.finalised_at;
  END IF;

  -- Lines of the finalised run cannot change.
  PERFORM set_config('app.user_id', v_maker::text, true);
  SELECT sum(l.amount_poisha) INTO v_before
    FROM hr.pay_run_lines l JOIN hr.pay_run_employees re ON re.id = l.run_employee_id WHERE re.run_id = v_run;
  IF coalesce(v_before, 0) = 0 THEN
    RAISE EXCEPTION 't187_approval failed: the maker sees no lines of the finalised run';
  END IF;
  UPDATE hr.pay_run_lines SET amount_poisha = amount_poisha + 1
   WHERE run_employee_id IN (SELECT id FROM hr.pay_run_employees WHERE run_id = v_run);
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  SELECT sum(l.amount_poisha) INTO v_after
    FROM hr.pay_run_lines l JOIN hr.pay_run_employees re ON re.id = l.run_employee_id WHERE re.run_id = v_run;
  IF v_rows <> 0 OR v_after IS DISTINCT FROM v_before THEN
    RAISE EXCEPTION 't187_approval failed: an UPDATE changed % line(s) of a finalised run (sum % -> %)',
      v_rows, v_before, v_after;
  END IF;

  v_state := NULL;
  BEGIN
    DELETE FROM hr.pay_run_lines WHERE run_employee_id IN (SELECT id FROM hr.pay_run_employees WHERE run_id = v_run);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't187_approval failed: DELETE on pay_run_lines was allowed';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't187_approval failed: DELETE expected 42501, got %: %', v_state, v_msg;
  END IF;

  v_state := NULL;
  BEGIN
    PERFORM hr.recalculate_components(v_run, ARRAY['HOUSE_RENT']);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't187_approval failed: recalculate_components ran on a finalised run';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%finalised%' THEN
    RAISE EXCEPTION 't187_approval failed: recalculating a finalised run expected 23514 "finalised", got %: %',
      v_state, v_msg;
  END IF;

  v_state := NULL;
  BEGIN
    UPDATE hr.pay_runs SET status = 'draft' WHERE id = v_run;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't187_approval failed: a finalised run went back to draft';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%finalised%' THEN
    RAISE EXCEPTION 't187_approval failed: finalised -> draft expected 23514 "finalised", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't187_approval failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't187_approval failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t187_approval
