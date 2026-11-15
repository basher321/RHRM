-- t143_classify: the creator (who also holds approve) cannot classify their own
-- observation (23514 "creator cannot classify"); a second user classifies it part_3 and
-- it closes with no objection; a part_3 observation cannot go to show_cause_issued
-- (23514 naming part_3 and show_cause_issued).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't143_classify';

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
  v_o1      uuid;
  v_o2      uuid;
  v_status  text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't143_classify failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T143-HO', 'T143 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T143-DV', 'T143 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T143-ZN', 'T143 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T143-BR', 'T143 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- The maker also holds approve, so the creator rule itself is tested.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t143_maker', 'T143 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, true, true, true FROM hr.resources r WHERE r.resource_code = 'audit_observations';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t143_maker', 'T143 Maker', '$argon2id$t143') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.audit_observations (source_kind, raised_by_kind, raised_by_office_id, concerned_office_id,
                                     title, description)
  VALUES ('complaint', 'icc', v_div, v_branch, 'T143 complaint 1', 'T143 minor issue') RETURNING id INTO v_o1;
  INSERT INTO hr.audit_observations (source_kind, raised_by_kind, raised_by_office_id, concerned_office_id,
                                     title, description)
  VALUES ('complaint', 'icc', v_div, v_branch, 'T143 complaint 2', 'T143 minor issue') RETURNING id INTO v_o2;

  -- The creator cannot classify.
  v_state := NULL;
  BEGIN
    UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_3' WHERE id = v_o1;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't143_classify failed: the creator classified their own observation';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%creator cannot classify%' THEN
    RAISE EXCEPTION 't143_classify failed: creator classifying expected 23514 "creator cannot classify", got %: %', v_state, v_msg;
  END IF;

  -- A second user classifies part_3; it closes with no objection.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_3' WHERE id IN (v_o1, v_o2);
  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.audit_observations SET status = 'closed_no_objection' WHERE id = v_o1;
  SELECT status INTO v_status FROM hr.audit_observations WHERE id = v_o1;
  IF v_status IS DISTINCT FROM 'closed_no_objection' THEN
    RAISE EXCEPTION 't143_classify failed: the part_3 observation is %, expected closed_no_objection', v_status;
  END IF;

  -- part_3 -> show_cause_issued fails.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.audit_observations SET status = 'show_cause_issued' WHERE id = v_o2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't143_classify failed: a part_3 observation moved to show_cause_issued';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%part_3%' OR v_msg NOT LIKE '%show_cause_issued%' THEN
    RAISE EXCEPTION 't143_classify failed: part_3 -> show_cause_issued expected 23514 naming part_3 and show_cause_issued, got %: %',
      v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't143_classify failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't143_classify failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t143_classify
