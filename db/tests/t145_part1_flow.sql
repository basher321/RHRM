-- t145_part1_flow: a part_1 para of an internal audit with one listed person.
-- hr.propose_charge_sheet_from_observation creates a draft charge sheet with
-- observation_id and source 'audit_part1', and the observation becomes
-- charge_sheet_proposed; for an unlisted employee it fails (23514 "not listed");
-- sent_to_hrd without approve fails (42501 "needs approve"), with approve it works;
-- settling while the charge sheet is issued fails (23514 "decided or cancelled") and
-- works once it is decided.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't145_part1_flow';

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
  v_listed  uuid;
  v_other   uuid;
  v_id      uuid;
  v_audit   uuid;
  v_obs     uuid;
  v_cs      uuid;
  v_csrow   hr.charge_sheets%ROWTYPE;
  v_status  text;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't145_part1_flow failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T145-HO', 'T145 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T145-DV', 'T145 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T145-ZN', 'T145 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T145-BR', 'T145 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: create and edit on audit_observations (no approve), create and edit on
  -- disciplinary_cases.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t145_maker', 'T145 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code <> 'employee_records'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'audit_observations', 'disciplinary_cases');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t145_maker', 'T145 Maker', '$argon2id$t145') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  FOR i IN 1..2 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T145-' || i, '145' || i, '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_id;
    IF i = 1 THEN v_listed := v_id; ELSE v_other := v_id; END IF;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2010-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  END LOOP;

  -- Internal audit, a para classified part_1 with one listed person.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to, report_received_on)
  VALUES ('internal', v_branch, 'T145 Audit Team', '2026-01-01', '2026-06-30', '2026-07-15') RETURNING id INTO v_audit;
  INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                     concerned_office_id, title, description, irregularity_amount_poisha)
  VALUES (v_audit, 'audit_para', '5', 'icc', v_div, v_branch, 'T145 para 5', 'T145 loan without security', 25000000)
  RETURNING id INTO v_obs;
  INSERT INTO hr.observation_persons (observation_id, employee_id, person_role)
  VALUES (v_obs, v_listed, 'responsible');
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_1' WHERE id = v_obs;

  -- Propose a charge sheet for the listed employee.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_cs := hr.propose_charge_sheet_from_observation(v_obs, v_listed, 'T145 sanctioned a loan without security');
  SELECT * INTO v_csrow FROM hr.charge_sheets WHERE id = v_cs;
  IF v_csrow.status IS DISTINCT FROM 'draft' OR v_csrow.observation_id IS DISTINCT FROM v_obs
     OR v_csrow.source IS DISTINCT FROM 'audit_part1' OR v_csrow.employee_id IS DISTINCT FROM v_listed THEN
    RAISE EXCEPTION 't145_part1_flow failed: proposed charge sheet is status % observation % source % employee %',
      v_csrow.status, v_csrow.observation_id, v_csrow.source, v_csrow.employee_id;
  END IF;
  SELECT status INTO v_status FROM hr.audit_observations WHERE id = v_obs;
  IF v_status IS DISTINCT FROM 'charge_sheet_proposed' THEN
    RAISE EXCEPTION 't145_part1_flow failed: after proposing, the observation is %, expected charge_sheet_proposed', v_status;
  END IF;

  -- An unlisted employee.
  v_state := NULL;
  BEGIN
    PERFORM hr.propose_charge_sheet_from_observation(v_obs, v_other, 'T145 not listed');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't145_part1_flow failed: a charge sheet was proposed for an unlisted employee';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%not listed%' THEN
    RAISE EXCEPTION 't145_part1_flow failed: unlisted employee expected 23514 "not listed", got %: %', v_state, v_msg;
  END IF;

  -- sent_to_hrd needs approve.
  v_state := NULL;
  BEGIN
    UPDATE hr.audit_observations SET status = 'sent_to_hrd' WHERE id = v_obs;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't145_part1_flow failed: sent_to_hrd without approve was accepted';
  ELSIF v_state <> '42501' OR v_msg NOT LIKE '%needs approve%' THEN
    RAISE EXCEPTION 't145_part1_flow failed: sent_to_hrd without approve expected 42501 "needs approve", got %: %', v_state, v_msg;
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.audit_observations SET status = 'sent_to_hrd' WHERE id = v_obs;

  -- The charge sheet is issued: settling fails.
  UPDATE hr.charge_sheets SET status = 'issued' WHERE id = v_cs;
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.audit_observations
       SET status = 'settled', settled_on = '2026-11-12', settlement_note = 'T145 try'
     WHERE id = v_obs;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't145_part1_flow failed: a part_1 case settled while its charge sheet is issued';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%decided or cancelled%' THEN
    RAISE EXCEPTION 't145_part1_flow failed: settling with an issued charge sheet expected 23514 "decided or cancelled", got %: %',
      v_state, v_msg;
  END IF;

  -- Decided: settling works.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.charge_sheets
     SET status = 'decided', decision = 'exonerated', decision_on = '2026-11-11', decision_order_no = 'T145-DEC-1'
   WHERE id = v_cs;
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.audit_observations
     SET status = 'settled', settled_on = '2026-11-12', settlement_note = 'T145 exonerated'
   WHERE id = v_obs;
  SELECT status INTO v_status FROM hr.audit_observations WHERE id = v_obs;
  IF v_status IS DISTINCT FROM 'settled' THEN
    RAISE EXCEPTION 't145_part1_flow failed: after the decision the observation is %, expected settled', v_status;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't145_part1_flow failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't145_part1_flow failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t145_part1_flow
