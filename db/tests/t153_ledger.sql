-- t153_ledger: UPDATE on hr.pf_ledger by rakub_app fails (42501 permission denied); an
-- adjustment debit larger than the balance fails (23514 "would make the balance ...
-- negative"); a lien of 300000 lowers pf_available from 1000000 to 700000 but leaves
-- pf_balance at 1000000.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't153_ledger';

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
  v_entry   uuid;
  v_bal     bigint;
  v_avail   bigint;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't153_ledger failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T153-HO', 'T153 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T153-DV', 'T153 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T153-ZN', 'T153 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T153-BR', 'T153 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t153_maker', 'T153 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'provident_fund', r.resource_code = 'provident_fund'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'provident_fund');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t153_maker', 'T153 Maker', '$argon2id$t153') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T153-1', '1531', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_emp, 'K', '2010-01-01', v_branch) RETURNING id INTO v_acc;

  -- Opening balance 1000000 (approve on provident_fund: superadmin).
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
  VALUES (v_acc, '2026-01-01', 'opening', 'credit', 1000000, 'T153 opening') RETURNING id INTO v_entry;

  -- UPDATE is rejected.
  v_state := NULL;
  BEGIN
    UPDATE hr.pf_ledger SET remarks = 'T153 changed' WHERE id = v_entry;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't153_ledger failed: UPDATE on hr.pf_ledger did not fail';
  ELSIF v_state <> '42501' OR v_msg NOT LIKE '%permission denied%pf_ledger%' THEN
    RAISE EXCEPTION 't153_ledger failed: ledger UPDATE expected 42501 permission denied on pf_ledger, got %: %',
      v_state, v_msg;
  END IF;

  -- A debit beyond the balance is rejected.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
    VALUES (v_acc, '2026-02-01', 'adjustment', 'debit', 1000001, 'T153 too large');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't153_ledger failed: a debit beyond the balance was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%would make the balance%negative%' THEN
    RAISE EXCEPTION 't153_ledger failed: over-debit expected 23514 "would make the balance negative", got %: %',
      v_state, v_msg;
  END IF;

  -- A lien lowers pf_available, not pf_balance.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_liens (account_id, amount_poisha, reason, marked_on)
  VALUES (v_acc, 300000, 'T153 lien', '2026-03-01');
  v_bal   := hr.pf_balance(v_acc, current_date);
  v_avail := hr.pf_available(v_acc, current_date);
  IF v_bal <> 1000000 OR v_avail <> 700000 THEN
    RAISE EXCEPTION 't153_ledger failed: balance % available %, expected 1000000 and 700000', v_bal, v_avail;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't153_ledger failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't153_ledger failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t153_ledger
