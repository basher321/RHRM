-- t151_index: an account's index_no is built as alphabet || '-' || the next 5-digit
-- pf_index_no ('R-NNNNN'); a second account for the same employee fails (23505 on
-- pf_accounts_employee_id_key); a contribution rate of 2600 bps fails (23514
-- "outside the allowed range") while 1000 bps is accepted.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't151_index';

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
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't151_index failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T151-HO', 'T151 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T151-DV', 'T151 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T151-ZN', 'T151 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T151-BR', 'T151 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: view/create/edit on provident_fund; view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t151_maker', 'T151 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'provident_fund', r.resource_code = 'provident_fund'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'provident_fund');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t151_maker', 'T151 Maker', '$argon2id$t151') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T151-1', '1511', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- index_no 'R-NNNNN'.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_emp, 'R', '2010-01-01', v_branch) RETURNING id, index_no INTO v_acc, v_index;
  IF v_index IS NULL OR v_index !~ '^R-[0-9]{5}$' THEN
    RAISE EXCEPTION 't151_index failed: index_no is %, expected R-NNNNN', v_index;
  END IF;

  -- One account per employee.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
    VALUES (v_emp, 'R', '2010-01-01', v_branch);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't151_index failed: a second account for the same employee was accepted';
  ELSIF v_state <> '23505' OR v_con IS DISTINCT FROM 'pf_accounts_employee_id_key' THEN
    RAISE EXCEPTION 't151_index failed: second account expected 23505 on pf_accounts_employee_id_key, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- Rate 2600 bps fails; 1000 bps is accepted.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from)
    VALUES (v_acc, 2600, '2010-01-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't151_index failed: a contribution rate of 2600 bps was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%outside the allowed range%' THEN
    RAISE EXCEPTION 't151_index failed: rate 2600 expected 23514 "outside the allowed range", got %: %', v_state, v_msg;
  END IF;
  INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from)
  VALUES (v_acc, 1000, '2010-01-01');
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't151_index failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't151_index failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t151_index
