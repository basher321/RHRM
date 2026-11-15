-- t161_prl_sanction: for an employee born 1968-01-10 (PRL 2027-01-10 .. 2028-01-09, 365
-- days): a sanction despatched 8 months before the PRL start fails (23514 "months
-- before the PRL start"); the maker cannot issue it (23514 "creator cannot issue"); a
-- second user issues it, which creates one approved PRL leave application for exactly
-- 2027-01-10 .. 2028-01-09 approved by that user; a second sanction for the employee
-- fails (23505 on prl_sanctions_employee_id_key).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't161_prl_sanction';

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
  v_san     uuid;
  v_row     hr.prl_sanctions%ROWTYPE;
  v_prl     uuid;
  v_count   integer;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't161_prl_sanction failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T161-HO', 'T161 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T161-DV', 'T161 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T161-ZN', 'T161 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T161-BR', 'T161 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: view/create/edit/approve on superannuation (so the maker-checker rule, not a
  -- missing permission, is what stops the maker); view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t161_maker', 'T161 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'superannuation', r.resource_code = 'superannuation',
         r.resource_code = 'superannuation'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'superannuation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t161_maker', 'T161 Maker', '$argon2id$t161') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T161-1', '1611', '1968-01-10', 'ssc', 'male', '1995-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '1995-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '1995-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  IF (SELECT prl_start_date FROM hr.employees WHERE id = v_emp) <> DATE '2027-01-10'
     OR (SELECT retirement_date FROM hr.employees WHERE id = v_emp) <> DATE '2028-01-09' THEN
    RAISE EXCEPTION 't161_prl_sanction failed: PRL dates are not 2027-01-10 .. 2028-01-09 (parameters changed?)';
  END IF;

  -- 8 months before the PRL start: too early.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.prl_sanctions (employee_id, despatch_date, prl_from, prl_to)
    VALUES (v_emp, '2026-05-10', '2027-01-10', '2028-01-09');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't161_prl_sanction failed: a sanction 8 months before PRL was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%months before the PRL start%' THEN
    RAISE EXCEPTION 't161_prl_sanction failed: early sanction expected 23514 "months before the PRL start", got %: %',
      v_state, v_msg;
  END IF;

  -- A valid sanction; the maker cannot issue it.
  INSERT INTO hr.prl_sanctions (employee_id, despatch_date, prl_from, prl_to)
  VALUES (v_emp, '2026-11-01', '2027-01-10', '2028-01-09') RETURNING id INTO v_san;
  v_state := NULL;
  BEGIN
    UPDATE hr.prl_sanctions SET status = 'issued' WHERE id = v_san;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't161_prl_sanction failed: the maker issued their own sanction';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%creator cannot issue%' THEN
    RAISE EXCEPTION 't161_prl_sanction failed: maker issue expected 23514 "creator cannot issue", got %: %', v_state, v_msg;
  END IF;

  -- A second user issues it: one approved PRL leave application.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.prl_sanctions SET status = 'issued' WHERE id = v_san;
  SELECT * INTO v_row FROM hr.prl_sanctions WHERE id = v_san;
  IF v_row.status <> 'issued' OR v_row.approved_by IS DISTINCT FROM v_sa OR v_row.despatch_no NOT LIKE 'DSP-%'
     OR v_row.last_office_id IS DISTINCT FROM v_branch THEN
    RAISE EXCEPTION 't161_prl_sanction failed: sanction status % approved_by % despatch % last office %',
      v_row.status, v_row.approved_by, v_row.despatch_no, v_row.last_office_id;
  END IF;
  SELECT id INTO v_prl FROM hr.leave_types WHERE is_prl AND is_active;
  SELECT count(*) INTO v_count
    FROM hr.leave_applications a
   WHERE a.employee_id = v_emp AND a.leave_type_id = v_prl AND a.status = 'approved'
     AND a.from_date = '2027-01-10' AND a.to_date = '2028-01-09' AND a.approved_by = v_sa;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't161_prl_sanction failed: % approved PRL leave applications for 2027-01-10 .. 2028-01-09, expected 1',
      v_count;
  END IF;

  -- A second sanction fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.prl_sanctions (employee_id, despatch_date, prl_from, prl_to)
    VALUES (v_emp, '2026-11-02', '2027-01-10', '2028-01-09');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't161_prl_sanction failed: a second sanction for the employee was accepted';
  ELSIF v_state <> '23505' OR v_con IS DISTINCT FROM 'prl_sanctions_employee_id_key' THEN
    RAISE EXCEPTION 't161_prl_sanction failed: second sanction expected 23505 on prl_sanctions_employee_id_key, got % on %: %',
      v_state, v_con, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't161_prl_sanction failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't161_prl_sanction failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t161_prl_sanction
