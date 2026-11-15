-- t149_action_taken: a part_1 para (para '7') of an internal audit; a charge sheet is
-- proposed from it, issued, punished with an issued censure and decided 'punished'.
-- v_disciplinary_action_taken shows the charge sheet with the audit number, para '7'
-- and the punishment kind.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't149_action_taken';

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
  v_audit   uuid;
  v_audit_no text;
  v_obs     uuid;
  v_cs      uuid;
  v_pun     uuid;
  v_row     record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't149_action_taken failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T149-HO', 'T149 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T149-DV', 'T149 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T149-ZN', 'T149 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T149-BR', 'T149 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t149_maker', 'T149 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code <> 'employee_records'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'audit_observations', 'disciplinary_cases');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t149_maker', 'T149 Maker', '$argon2id$t149') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T149-1', '1491', '1985-01-01', 'ssc', 'female', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Audit, part_1 para 7 with the employee listed.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to, report_received_on)
  VALUES ('internal', v_branch, 'T149 Audit Team', '2026-01-01', '2026-06-30', '2026-07-05')
  RETURNING id, audit_no INTO v_audit, v_audit_no;
  INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                     concerned_office_id, title, description)
  VALUES (v_audit, 'audit_para', '7', 'icc', v_div, v_branch, 'T149 para 7', 'T149 register not kept')
  RETURNING id INTO v_obs;
  INSERT INTO hr.observation_persons (observation_id, employee_id, person_role) VALUES (v_obs, v_emp, 'responsible');
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_1' WHERE id = v_obs;

  -- Charge sheet: proposed by the maker, issued by the superadmin.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_cs := hr.propose_charge_sheet_from_observation(v_obs, v_emp, 'T149 failed to keep the register');
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.charge_sheets SET status = 'issued' WHERE id = v_cs;

  -- Censure: made by the maker, issued by the superadmin; then the decision.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.punishments (order_no, order_date, employee_id, charge_sheet_id, punishment_kind, effective_from)
  VALUES ('T149-PU-1', '2026-11-01', v_emp, v_cs, 'censure', '2026-11-01') RETURNING id INTO v_pun;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.punishments SET status = 'issued' WHERE id = v_pun;
  UPDATE hr.charge_sheets
     SET status = 'decided', decision = 'punished', decision_on = '2026-11-01', decision_order_no = 'T149-DEC-1'
   WHERE id = v_cs;

  SELECT * INTO v_row FROM hr.v_disciplinary_action_taken a WHERE a.charge_sheet_id = v_cs;
  IF v_row.charge_sheet_id IS NULL OR v_row.audit_no IS DISTINCT FROM v_audit_no OR v_row.para_no IS DISTINCT FROM '7'
     OR v_row.decision IS DISTINCT FROM 'punished' OR v_row.punishments IS NULL OR v_row.punishments NOT LIKE '%censure%' THEN
    RAISE EXCEPTION 't149_action_taken failed: action-taken row audit % (expected %) para % decision % punishments %',
      v_row.audit_no, v_audit_no, v_row.para_no, v_row.decision, v_row.punishments;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't149_action_taken failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't149_action_taken failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t149_action_taken
