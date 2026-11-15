-- t168_scholarship: under a test scholarship scheme (minimum GPA 4.00, amount 500000) an
-- employee_self_service user submits for their own daughter (GPA 4.50, exam year
-- 2025); a GPA of 3.50 fails (23514 "below the scheme minimum"); a second application
-- for the same daughter, scheme and year fails (23505 on
-- welfare_applications_scholarship_uq); a second user approves it; marking it paid writes
-- one 'payment' debit of 500000 to the welfare fund ledger.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't168_scholarship';

DO $$
DECLARE
  v_sa      uuid;
  v_self    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_emp     uuid;
  v_scheme  uuid;
  v_app     uuid;
  v_row     hr.welfare_applications%ROWTYPE;
  v_count   integer;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't168_scholarship failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T168-HO', 'T168 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T168-DV', 'T168 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T168-ZN', 'T168 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T168-BR', 'T168 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T168-1', '1681', '1980-01-01', 'ssc', 'female', '2005-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2005-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2005-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t168_self', 'T168 Employee', '$argon2id$t168', v_emp) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  -- Test scheme: minimum GPA 4.00, Tk 5,000.
  INSERT INTO hr.welfare_schemes (scheme_code, name_en, scheme_kind, min_gpa_x100, amount_poisha)
  VALUES ('t168_scholarship', 'T168 Scholarship', 'scholarship', 400, 500000) RETURNING id INTO v_scheme;

  -- The employee submits for their daughter; a low GPA fails.
  PERFORM set_config('app.user_id', v_self::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.welfare_applications (employee_id, scheme_id, beneficiary_name, beneficiary_relation,
                                         exam_year, gpa_x100, institution, amount_poisha)
    VALUES (v_emp, v_scheme, 'T168 Daughter', 'daughter', 2025, 350, 'T168 School', 500000);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't168_scholarship failed: a scholarship with GPA 3.50 under a 4.00 minimum was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%below the scheme minimum%' THEN
    RAISE EXCEPTION 't168_scholarship failed: low GPA expected 23514 "below the scheme minimum", got %: %', v_state, v_msg;
  END IF;
  INSERT INTO hr.welfare_applications (employee_id, scheme_id, beneficiary_name, beneficiary_relation,
                                       exam_year, gpa_x100, institution, amount_poisha)
  VALUES (v_emp, v_scheme, 'T168 Daughter', 'daughter', 2025, 450, 'T168 School', 500000) RETURNING id INTO v_app;

  -- A duplicate for the same daughter, scheme and year fails.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.welfare_applications (employee_id, scheme_id, beneficiary_name, beneficiary_relation,
                                         exam_year, gpa_x100, institution, amount_poisha)
    VALUES (v_emp, v_scheme, 'T168 Daughter', 'daughter', 2025, 480, 'T168 School', 400000);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't168_scholarship failed: a duplicate scholarship was accepted';
  ELSIF v_state <> '23505' OR v_con IS DISTINCT FROM 'welfare_applications_scholarship_uq' THEN
    RAISE EXCEPTION 't168_scholarship failed: duplicate expected 23505 on welfare_applications_scholarship_uq, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- A second user approves and pays it: one fund ledger debit.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.welfare_applications SET status = 'approved' WHERE id = v_app;
  SELECT * INTO v_row FROM hr.welfare_applications WHERE id = v_app;
  IF v_row.status <> 'approved' OR v_row.approved_by IS DISTINCT FROM v_sa OR v_row.submitted_by IS DISTINCT FROM v_self THEN
    RAISE EXCEPTION 't168_scholarship failed: after approval status % approved_by % submitted_by %',
      v_row.status, v_row.approved_by, v_row.submitted_by;
  END IF;
  UPDATE hr.welfare_applications SET status = 'paid', paid_on = '2026-11-10', payment_ref = 'T168-PAY' WHERE id = v_app;
  SELECT count(*) INTO v_count
    FROM hr.welfare_fund_ledger l
   WHERE l.application_id = v_app AND l.entry_kind = 'payment' AND l.entry_side = 'debit'
     AND l.amount_poisha = 500000 AND l.entry_date = '2026-11-10';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't168_scholarship failed: paying wrote % fund ledger debits of 500000, expected 1', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't168_scholarship failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't168_scholarship failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t168_scholarship
