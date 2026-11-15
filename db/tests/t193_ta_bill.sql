-- t193_ta_bill: the test closes every open DA rate and adds its own: grades 1-8 at
-- 50000 poisha a day. Officer E (grade 6) has a self-service user; officer G is grade 9.
--   * E's own user drafts a bill with two lines:
--       2026-10-05 Rajshahi -> Dhaka, bus,   fare 150000, 2 DA days (200), other 20000
--         -> da_rate_poisha 50000, line_total 150000 + 20000 + 200 x 50000 / 100 = 270000
--       2026-10-07 Dhaka -> Rajshahi, train, fare 30000 -> line_total 30000
--     so amount_claimed_poisha = 300000.
--   * A line on G's bill (grade 9, no rate) fails with 23514 mentioning 'no DA rate'.
--   * Three different users: E's user submits, an HR checker (salary_allowances
--     view/create/edit) checks, superadmin approves.
--   * Approving 300001 fails with 23514 'exceeds amount claimed'; approving 250000
--     without comments fails with 23514 mentioning 'comments'; 250000 with comments
--     is approved.
--   * DELETE on hr.ta_bill_lines fails with 42501.
-- Needs the seeds db/seed/021_payroll.sql and db/seed/022_salary_bonus_tax.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't193_ta_bill';

DO $$
DECLARE
  v_sa       uuid;
  v_self     uuid;
  v_chk      uuid;
  v_role     uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_branch   uuid;
  v_scale    uuid;
  v_g6       uuid;
  v_g9       uuid;
  v_ee       uuid;
  v_eg       uuid;
  v_id       uuid;
  v_fix      uuid;
  v_from     date;
  v_bill     uuid;
  v_bill_g   uuid;
  v_line1    uuid;
  v_row      record;
  v_rate     bigint;
  v_total    bigint;
  r          record;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't193_ta_bill failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  IF NOT EXISTS (SELECT 1 FROM hr.number_sequences WHERE seq_key = 'ta_bill_no') THEN
    RAISE EXCEPTION 't193_ta_bill failed: salary seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T193-HO', 'T193 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T193-DV', 'T193 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T193-ZN', 'T193 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T193-BR', 'T193 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Pay: a test scale with grades 6 and 9.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t193_scale', 'T193 Pay Scale', '2005-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 6, 5441000, 5441000) RETURNING id INTO v_g6;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 9, 2200000, 2200000) RETURNING id INTO v_g9;
  PERFORM hr.generate_grade_steps(v_g6);
  PERFORM hr.generate_grade_steps(v_g9);

  -- HR checker: salary_allowances view/create/edit, pay_fixation view/create.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t193_checker', 'T193 HR checker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, res.id, true, p.c, p.e
    FROM hr.resources res
    JOIN (VALUES ('salary_allowances', true, true), ('pay_fixation', true, false), ('employee_records', false, false))
         AS p (code, c, e) ON p.code = res.resource_code;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t193_checker', 'T193 HR checker', '$argon2id$t193c') RETURNING id INTO v_chk;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_chk, v_role, 'all_offices');

  -- Employees E (grade 6) and G (grade 9).
  FOR r IN SELECT * FROM (VALUES ('E', 1), ('G', 2)) AS t (tag, n) ORDER BY n LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T193-' || r.tag, '193' || r.n, '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2010-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    PERFORM set_config('app.user_id', v_chk::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    VALUES (v_id, CASE r.tag WHEN 'E' THEN v_g6 ELSE v_g9 END, 1,
            CASE r.tag WHEN 'E' THEN 5441000 ELSE 2200000 END, 'initial', '2010-01-01')
    RETURNING id INTO v_fix;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
    IF r.tag = 'E' THEN v_ee := v_id; ELSE v_eg := v_id; END IF;
  END LOOP;

  -- E's self-service user.
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t193_self', 'T193 Employee E', '$argon2id$t193s', v_ee) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  -- The test's own DA rates: close the open ones, then grades 1-8 at 50000.
  UPDATE hr.ta_da_rates SET effective_to = effective_from + 1 WHERE effective_to IS NULL;
  SELECT coalesce(max(effective_to), DATE '2000-01-01') INTO v_from FROM hr.ta_da_rates;
  IF v_from > DATE '2026-10-05' THEN
    RAISE EXCEPTION 't193_ta_bill failed: existing DA rates run until %, after the test journeys', v_from;
  END IF;
  INSERT INTO hr.ta_da_rates (grade_from, grade_to, da_per_day_poisha, effective_from)
  VALUES (1, 8, 50000, v_from);

  -- E drafts a bill with two lines.
  PERFORM set_config('app.user_id', v_self::text, true);
  INSERT INTO hr.ta_bills (employee_id, purpose) VALUES (v_ee, 'T193 inspection visit') RETURNING id INTO v_bill;
  INSERT INTO hr.ta_bill_lines (bill_id, journey_date, from_place, to_place, travel_mode, fare_poisha,
                                da_days_x100, other_poisha)
  VALUES (v_bill, '2026-10-05', 'Rajshahi', 'Dhaka', 'bus', 150000, 200, 20000) RETURNING id INTO v_line1;
  INSERT INTO hr.ta_bill_lines (bill_id, journey_date, from_place, to_place, travel_mode, fare_poisha)
  VALUES (v_bill, '2026-10-07', 'Dhaka', 'Rajshahi', 'train', 30000);
  SELECT da_rate_poisha, line_total_poisha INTO v_rate, v_total FROM hr.ta_bill_lines WHERE id = v_line1;
  IF v_rate IS DISTINCT FROM 50000 OR v_total IS DISTINCT FROM 270000 THEN
    RAISE EXCEPTION 't193_ta_bill failed: line 1 da_rate % total %, expected 50000 and 270000', v_rate, v_total;
  END IF;
  SELECT * INTO v_row FROM hr.ta_bills WHERE id = v_bill;
  IF v_row.amount_claimed_poisha IS DISTINCT FROM 300000 OR v_row.bill_no IS NULL OR v_row.bill_no NOT LIKE 'TA-%' THEN
    RAISE EXCEPTION 't193_ta_bill failed: amount_claimed % bill_no %, expected 300000 and TA-NNNNNN',
      v_row.amount_claimed_poisha, v_row.bill_no;
  END IF;

  -- No DA rate for grade 9.
  PERFORM set_config('app.user_id', v_chk::text, true);
  INSERT INTO hr.ta_bills (employee_id, purpose) VALUES (v_eg, 'T193 grade 9 visit') RETURNING id INTO v_bill_g;
  v_state := NULL;
  BEGIN
    INSERT INTO hr.ta_bill_lines (bill_id, journey_date, from_place, to_place, travel_mode, fare_poisha, da_days_x100)
    VALUES (v_bill_g, '2026-10-05', 'Rajshahi', 'Bogura', 'bus', 50000, 100);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't193_ta_bill failed: a line for a grade with no DA rate was saved';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%no DA rate%' THEN
    RAISE EXCEPTION 't193_ta_bill failed: missing DA rate expected 23514 "no DA rate", got %: %', v_state, v_msg;
  END IF;

  -- Submit (E), check (HR checker).
  PERFORM set_config('app.user_id', v_self::text, true);
  UPDATE hr.ta_bills SET status = 'submitted' WHERE id = v_bill;
  PERFORM set_config('app.user_id', v_chk::text, true);
  UPDATE hr.ta_bills SET status = 'checked' WHERE id = v_bill;

  -- Approve (superadmin): above claimed fails, below without comments fails.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.ta_bills SET status = 'approved', amount_approved_poisha = 300001 WHERE id = v_bill;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't193_ta_bill failed: an approval above the claimed amount was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%exceeds amount claimed%' THEN
    RAISE EXCEPTION 't193_ta_bill failed: above claimed expected 23514 "exceeds amount claimed", got %: %', v_state, v_msg;
  END IF;
  v_state := NULL;
  BEGIN
    UPDATE hr.ta_bills SET status = 'approved', amount_approved_poisha = 250000 WHERE id = v_bill;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't193_ta_bill failed: an approval below the claimed amount without comments was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%comments%' THEN
    RAISE EXCEPTION 't193_ta_bill failed: below claimed without comments expected 23514 "comments", got %: %', v_state, v_msg;
  END IF;
  UPDATE hr.ta_bills SET status = 'approved', amount_approved_poisha = 250000,
                         comments = 'T193 one DA day not admissible'
   WHERE id = v_bill;
  SELECT * INTO v_row FROM hr.ta_bills WHERE id = v_bill;
  IF v_row.status <> 'approved' OR v_row.amount_approved_poisha <> 250000
     OR v_row.submitted_by IS DISTINCT FROM v_self OR v_row.checked_by IS DISTINCT FROM v_chk
     OR v_row.approved_by IS DISTINCT FROM v_sa OR v_row.approved_at IS NULL THEN
    RAISE EXCEPTION 't193_ta_bill failed: approved bill status % approved % submitted_by % checked_by % approved_by %',
      v_row.status, v_row.amount_approved_poisha, v_row.submitted_by, v_row.checked_by, v_row.approved_by;
  END IF;

  -- Nothing is deleted.
  PERFORM set_config('app.user_id', v_chk::text, true);
  v_state := NULL;
  BEGIN
    DELETE FROM hr.ta_bill_lines WHERE bill_id = v_bill;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't193_ta_bill failed: DELETE on hr.ta_bill_lines was allowed';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't193_ta_bill failed: DELETE expected 42501, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't193_ta_bill failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't193_ta_bill failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t193_ta_bill
