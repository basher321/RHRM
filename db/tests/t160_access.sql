-- t160_access: employees S and A at a branch of zone A, B at a branch of zone B, each
-- with a PF account and an opening entry. A self-service user linked to S sees S's
-- account and ledger rows only; a zone user (provident_fund view, office tree of zone A)
-- sees the accounts and ledger rows of S and A but none of B; a user who can see every
-- employee but has no provident_fund view sees no account, ledger or statement rows.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't160_access';

DO $$
DECLARE
  v_sa      uuid;
  v_self    uuid;
  v_zoneu   uuid;
  v_nopf    uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone_a  uuid;
  v_zone_b  uuid;
  v_br_a    uuid;
  v_br_b    uuid;
  v_es      uuid;
  v_ea      uuid;
  v_eb      uuid;
  v_id      uuid;
  v_acc_s   uuid;
  v_acc_a   uuid;
  v_acc_b   uuid;
  v_acc     uuid;
  v_count   integer;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't160_access failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T160-HO', 'T160 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T160-DV', 'T160 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T160-ZA', 'T160 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T160-ZB', 'T160 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T160-BA', 'T160 Branch A', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T160-BB', 'T160 Branch B', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  -- Employees S and A at branch A, B at branch B; an account and an opening for each
  -- (superadmin: create and approve on provident_fund).
  FOR r IN SELECT * FROM (VALUES ('S', 1), ('A', 2), ('B', 3)) AS t (tag, n) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T160-' || r.tag, '160' || r.n, '1985-01-01', 'ssc', 'male', '2010-01-01',
            CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END)
    RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END, d.id, p.id, 'appointment', '2010-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
    VALUES (v_id, 'Z', '2010-01-01', CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END) RETURNING id INTO v_acc;
    INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
    VALUES (v_acc, '2026-01-01', 'opening', 'credit', 100000 * r.n, 'T160 opening ' || r.tag);
    CASE r.tag
      WHEN 'S' THEN v_es := v_id; v_acc_s := v_acc;
      WHEN 'A' THEN v_ea := v_id; v_acc_a := v_acc;
      ELSE          v_eb := v_id; v_acc_b := v_acc;
    END CASE;
  END LOOP;

  -- Users: self-service for S; zone A PF viewer; all-offices employee viewer without PF.
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t160_self', 'T160 Employee', '$argon2id$t160s', v_es) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t160_zone', 'T160 Zone PF Viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, res.id, true FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'provident_fund');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t160_zone', 'T160 Zone User', '$argon2id$t160z') RETURNING id INTO v_zoneu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_zoneu, v_role, 'office_tree', v_zone_a);

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t160_nopf', 'T160 No PF') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, res.id, true FROM hr.resources res WHERE res.resource_code = 'employee_records';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t160_nopf', 'T160 No PF User', '$argon2id$t160n') RETURNING id INTO v_nopf;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_nopf, v_role, 'all_offices');

  -- Self-service: own account and ledger only.
  PERFORM set_config('app.user_id', v_self::text, true);
  SELECT count(*) INTO v_count FROM hr.pf_ledger WHERE account_id = v_acc_s;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't160_access failed: the self-service user sees % own ledger rows, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pf_ledger WHERE account_id <> v_acc_s;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't160_access failed: the self-service user sees % ledger rows of other accounts', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pf_accounts WHERE id <> v_acc_s;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't160_access failed: the self-service user sees % other accounts', v_count;
  END IF;

  -- Zone A user: S and A, not B.
  PERFORM set_config('app.user_id', v_zoneu::text, true);
  SELECT count(*) INTO v_count FROM hr.pf_accounts WHERE id IN (v_acc_s, v_acc_a);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 't160_access failed: the zone user sees % zone A accounts, expected 2', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pf_ledger WHERE account_id IN (v_acc_s, v_acc_a);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 't160_access failed: the zone user sees % zone A ledger rows, expected 2', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pf_accounts WHERE id = v_acc_b;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't160_access failed: the zone user sees the zone B account';
  END IF;
  SELECT count(*) INTO v_count FROM hr.pf_ledger WHERE account_id = v_acc_b;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't160_access failed: the zone user sees % zone B ledger rows', v_count;
  END IF;

  -- No provident_fund view: nothing.
  PERFORM set_config('app.user_id', v_nopf::text, true);
  IF NOT hr.can_see_employee(v_eb) THEN
    RAISE EXCEPTION 't160_access failed: the no-PF user cannot see employee B (setup)';
  END IF;
  SELECT count(*) INTO v_count FROM hr.pf_accounts WHERE id IN (v_acc_s, v_acc_a, v_acc_b);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't160_access failed: the user without provident_fund view sees % accounts', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pf_ledger WHERE account_id IN (v_acc_s, v_acc_a, v_acc_b);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't160_access failed: the user without provident_fund view sees % ledger rows', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.v_pf_statement WHERE account_id IN (v_acc_s, v_acc_a, v_acc_b);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't160_access failed: the user without provident_fund view sees % statement rows', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't160_access failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't160_access failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t160_access
