-- t148_liabilities: a PRL employee with liability 100000 and 30000 recovered appears in
-- v_retired_liabilities with outstanding 70000; an active employee with a liability
-- does not appear; recovered above the liability fails (23514 on
-- observation_persons_recovered_ck).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't148_liabilities';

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
  v_prl     uuid;
  v_active  uuid;
  v_id      uuid;
  v_audit   uuid;
  v_obs     uuid;
  v_row     record;
  v_count   integer;
  r         record;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't148_liabilities failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T148-HO', 'T148 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T148-DV', 'T148 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T148-ZN', 'T148 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T148-BR', 'T148 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t148_maker', 'T148 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r2.id, true, r2.resource_code = 'audit_observations', r2.resource_code = 'audit_observations'
    FROM hr.resources r2 WHERE r2.resource_code IN ('employee_records', 'audit_observations');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t148_maker', 'T148 Maker', '$argon2id$t148') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- One employee on PRL, one employed.
  FOR r IN SELECT * FROM (VALUES (1, 'prl'), (2, 'employed')) AS t (n, st) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T148-' || r.n, '148' || r.n, '1970-01-01', 'ssc', 'male', '1995-01-01', v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '1995-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '1995-01-01' FROM hr.employment_statuses s WHERE s.status_code = r.st;
    IF r.n = 1 THEN v_prl := v_id; ELSE v_active := v_id; END IF;
  END LOOP;

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to, report_received_on)
  VALUES ('special', v_branch, 'T148 Special Audit', '2025-01-01', '2025-12-31', '2026-02-01') RETURNING id INTO v_audit;
  INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                     concerned_office_id, title, description, irregularity_amount_poisha)
  VALUES (v_audit, 'audit_para', '9', 'icc', v_div, v_branch, 'T148 para 9', 'T148 shortage', 150000)
  RETURNING id INTO v_obs;
  INSERT INTO hr.observation_persons (observation_id, employee_id, person_role, liability_amount_poisha,
                                      liability_recovered_poisha)
  VALUES (v_obs, v_prl, 'responsible', 100000, 30000),
         (v_obs, v_active, 'responsible', 50000, 0);

  SELECT * INTO v_row FROM hr.v_retired_liabilities l WHERE l.employee_id = v_prl AND l.observation_id = v_obs;
  IF v_row.employee_id IS NULL OR v_row.liability_poisha <> 100000 OR v_row.recovered_poisha <> 30000
     OR v_row.outstanding_poisha <> 70000 THEN
    RAISE EXCEPTION 't148_liabilities failed: PRL row liability % recovered % outstanding %, expected 100000, 30000, 70000',
      v_row.liability_poisha, v_row.recovered_poisha, v_row.outstanding_poisha;
  END IF;
  SELECT count(*) INTO v_count FROM hr.v_retired_liabilities l WHERE l.employee_id = v_active;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't148_liabilities failed: the active employee appears % times in v_retired_liabilities', v_count;
  END IF;

  -- Recovered above the liability.
  v_state := NULL;
  BEGIN
    UPDATE hr.observation_persons SET liability_recovered_poisha = 200000
     WHERE observation_id = v_obs AND employee_id = v_prl;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't148_liabilities failed: recovered above the liability was accepted';
  ELSIF v_state <> '23514' OR v_con IS DISTINCT FROM 'observation_persons_recovered_ck' THEN
    RAISE EXCEPTION 't148_liabilities failed: over-recovery expected 23514 on observation_persons_recovered_ck, got % on %: %',
      v_state, v_con, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't148_liabilities failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't148_liabilities failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t148_liabilities
