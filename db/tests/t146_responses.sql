-- t146_responses: responses at branch, controlling-authority and head-office level appear
-- in v_internal_audit_register in branch_answer, controlling_authority_comment and
-- division_ho_comment; a branch user of another branch (who sees the observation only
-- through its raised-by office) cannot add a branch response (42501 "concerned office").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't146_responses';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_bu_a    uuid;
  v_bu_b    uuid;
  v_role    uuid;
  v_vrole   uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_br_a    uuid;
  v_br_b    uuid;
  v_audit   uuid;
  v_obs     uuid;
  v_row     record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't146_responses failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T146-HO', 'T146 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T146-DV', 'T146 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T146-ZN', 'T146 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T146-BA', 'T146 Branch A', 'branch', v_zone, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T146-BB', 'T146 Branch B', 'branch', v_zone, v_dist) RETURNING id INTO v_br_b;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t146_maker', 'T146 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, true, true FROM hr.resources r WHERE r.resource_code = 'audit_observations';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t146_maker', 'T146 Maker', '$argon2id$t146') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- Branch users (view on audit_observations, own office): A and B.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t146_branch', 'T146 Branch') RETURNING id INTO v_vrole;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_vrole, r.id, true FROM hr.resources r WHERE r.resource_code = 'audit_observations';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t146_branch_a', 'T146 Branch A User', '$argon2id$t146a') RETURNING id INTO v_bu_a;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_bu_a, v_vrole, 'own_office', v_br_a);
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t146_branch_b', 'T146 Branch B User', '$argon2id$t146b') RETURNING id INTO v_bu_b;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_bu_b, v_vrole, 'own_office', v_br_b);

  -- Internal audit of branch A; the para is raised by branch B (so B's user can see it).
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.audits (audit_kind, audited_office_id, auditor_text, period_from, period_to, report_received_on)
  VALUES ('internal', v_br_a, 'T146 Audit Team', '2026-01-01', '2026-06-30', '2026-07-20') RETURNING id INTO v_audit;
  INSERT INTO hr.audit_observations (audit_id, source_kind, para_no, raised_by_kind, raised_by_office_id,
                                     concerned_office_id, title, description)
  VALUES (v_audit, 'audit_para', '3', 'branch', v_br_b, v_br_a, 'T146 para 3', 'T146 vouchers missing')
  RETURNING id INTO v_obs;

  -- Responses at three levels.
  PERFORM set_config('app.user_id', v_bu_a::text, true);
  INSERT INTO hr.observation_responses (observation_id, response_level, response_text, responded_on)
  VALUES (v_obs, 'branch', 'T146 branch answer', '2026-08-01');
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.observation_responses (observation_id, response_level, response_text, responded_on)
  VALUES (v_obs, 'controlling_authority', 'T146 controlling comment', '2026-08-10');
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.observation_responses (observation_id, response_level, response_text, responded_on)
  VALUES (v_obs, 'head_office', 'T146 head office comment', '2026-08-20');

  SELECT * INTO v_row FROM hr.v_internal_audit_register r WHERE r.observation_id = v_obs;
  IF v_row.branch_answer IS DISTINCT FROM 'T146 branch answer'
     OR v_row.controlling_authority_comment IS DISTINCT FROM 'T146 controlling comment'
     OR v_row.division_ho_comment IS DISTINCT FROM 'T146 head office comment' THEN
    RAISE EXCEPTION 't146_responses failed: register shows branch "%", controlling "%", division/HO "%"',
      v_row.branch_answer, v_row.controlling_authority_comment, v_row.division_ho_comment;
  END IF;

  -- Branch B's user sees the observation but is outside the concerned office.
  PERFORM set_config('app.user_id', v_bu_b::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.observation_responses (observation_id, response_level, response_text, responded_on)
    VALUES (v_obs, 'branch', 'T146 wrong branch', '2026-08-02');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't146_responses failed: a user outside the concerned office added a branch response';
  ELSIF v_state <> '42501' OR v_msg NOT LIKE '%concerned office%' THEN
    RAISE EXCEPTION 't146_responses failed: outside branch response expected 42501 "concerned office", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't146_responses failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't146_responses failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t146_responses
