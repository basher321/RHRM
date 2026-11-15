-- t142_audits: a new audit gets audit_no 'AUD-...' and fiscal_year from
-- report_received_on (2026-07-01 -> 2026); a duplicate para_no in the same audit fails
-- (23505 on audit_observations_audit_para_uq); closing the audit while an observation
-- is open fails (23514 "open observation").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't142_audits';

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
  v_audit   uuid;
  v_row     hr.audits%ROWTYPE;
  v_state   text;
  v_msg     text;
  v_con     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't142_audits failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T142-HO', 'T142 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T142-DV', 'T142 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T142-ZN', 'T142 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T142-BR', 'T142 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t142_maker', 'T142 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, true, true FROM hr.resources r WHERE r.resource_code = 'audit_observations';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t142_maker', 'T142 Maker', '$argon2id$t142') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to, report_received_on)
  VALUES ('internal', v_branch, 'T142 Internal Audit Team', '2026-01-01', '2026-06-30', '2026-07-01')
  RETURNING id INTO v_audit;
  SELECT * INTO v_row FROM hr.audits WHERE id = v_audit;
  IF v_row.audit_no IS NULL OR v_row.audit_no NOT LIKE 'AUD-%' THEN
    RAISE EXCEPTION 't142_audits failed: audit_no is %, expected AUD-...', v_row.audit_no;
  END IF;
  IF v_row.fiscal_year IS DISTINCT FROM 2026::smallint THEN
    RAISE EXCEPTION 't142_audits failed: fiscal_year is %, expected 2026 for a report received on 2026-07-01', v_row.fiscal_year;
  END IF;

  INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                     concerned_office_id, title, description)
  VALUES (v_audit, 'audit_para', '1', 'icc', v_div, v_branch, 'T142 para 1', 'T142 cash difference');

  -- Duplicate para_no.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                       concerned_office_id, title, description)
    VALUES (v_audit, 'audit_para', '1', 'icc', v_div, v_branch, 'T142 para 1 again', 'T142 duplicate');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't142_audits failed: a duplicate para_no was accepted';
  ELSIF v_state <> '23505' OR v_con IS DISTINCT FROM 'audit_observations_audit_para_uq' THEN
    RAISE EXCEPTION 't142_audits failed: duplicate para expected 23505 on audit_observations_audit_para_uq, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- Closing with an open observation.
  v_state := NULL;
  BEGIN
    UPDATE hr.audits SET status = 'closed' WHERE id = v_audit;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't142_audits failed: an audit with an open observation was closed';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%open observation%' THEN
    RAISE EXCEPTION 't142_audits failed: closing expected 23514 "open observation", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't142_audits failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't142_audits failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t142_audits
