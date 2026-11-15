-- t147_bb_report: for one test branch, a Bangladesh Bank audit received 2026-10-10 with
-- 3 paras (unsettled at the start of November) and one received 2026-11-05 with 2 paras;
-- one October para is closed (part_3, no objection) with settled_on 2026-11-20.
-- hr.bb_audit_report('2026-11-01') for that branch gives unsettled_at_month_start 3,
-- received_in_month 2, settled_in_month 1 and unsettled_at_month_end 4.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't147_bb_report';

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
  v_a1      uuid;
  v_a2      uuid;
  v_first   uuid;
  v_id      uuid;
  v_row     record;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't147_bb_report failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T147-HO', 'T147 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T147-DV', 'T147 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T147-ZN', 'T147 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T147-BR', 'T147 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t147_maker', 'T147 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, true, true FROM hr.resources r WHERE r.resource_code = 'audit_observations';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t147_maker', 'T147 Maker', '$argon2id$t147') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to, report_received_on)
  VALUES ('bangladesh_bank', v_branch, 'T147 Bangladesh Bank team', '2025-07-01', '2026-06-30', '2026-10-10')
  RETURNING id INTO v_a1;
  INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to, report_received_on)
  VALUES ('bangladesh_bank', v_branch, 'T147 Bangladesh Bank team', '2026-07-01', '2026-09-30', '2026-11-05')
  RETURNING id INTO v_a2;

  FOR i IN 1..3 LOOP
    INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                       concerned_office_id, title, description)
    VALUES (v_a1, 'audit_para', i::text, 'other', v_div, v_branch, 'T147 October para ' || i, 'T147')
    RETURNING id INTO v_id;
    IF i = 1 THEN v_first := v_id; END IF;
  END LOOP;
  FOR i IN 1..2 LOOP
    INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                       concerned_office_id, title, description)
    VALUES (v_a2, 'audit_para', i::text, 'other', v_div, v_branch, 'T147 November para ' || i, 'T147');
  END LOOP;

  -- Para 1 of the October report: part_3, closed with no objection on 2026-11-20.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_3' WHERE id = v_first;
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.audit_observations SET status = 'closed_no_objection', settled_on = '2026-11-20' WHERE id = v_first;

  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT * INTO v_row FROM hr.bb_audit_report('2026-11-01') r WHERE r.office_id = v_branch;
  IF v_row.office_id IS NULL
     OR v_row.unsettled_at_month_start <> 3 OR v_row.received_in_month <> 2
     OR v_row.settled_in_month <> 1 OR v_row.unsettled_at_month_end <> 4 THEN
    RAISE EXCEPTION 't147_bb_report failed: start % received % settled % end %, expected 3, 2, 1 and 4',
      v_row.unsettled_at_month_start, v_row.received_in_month, v_row.settled_in_month, v_row.unsettled_at_month_end;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't147_bb_report failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't147_bb_report failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t147_bb_report
