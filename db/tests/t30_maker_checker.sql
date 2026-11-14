-- t30_maker_checker: a maker cannot approve their own request (23514 from
-- approval_requests_maker_checker_ck); a checker without approve permission is rejected
-- (RLS hides the request: 0 rows updated, still pending); an over-limit amount is
-- rejected (23514); a valid approval sets decided_at; a decided request cannot change
-- (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't30_maker_checker';

DO $$
DECLARE
  v_sa       uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_branch   uuid;
  v_leave    uuid;
  v_r_maker  uuid;
  v_r_check  uuid;
  v_r_view   uuid;
  v_maker    uuid;
  v_checker  uuid;
  v_viewer   uuid;
  v_big      uuid;   -- Tk 7,00,000
  v_small    uuid;   -- Tk 1,00,000
  v_rows     int;
  v_status   text;
  v_decided  timestamptz;
  v_state    text;
  v_msg      text;
  v_con      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't30_maker_checker failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  -- Test office: HO > division > zone > branch.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T30-HO', 'T30 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T30-DV', 'T30 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T30-ZN', 'T30 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T30-BR', 'T30 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Roles on leave: maker (view, create), checker (view, approve), viewer (view only).
  SELECT id INTO v_leave FROM hr.resources WHERE resource_code = 'leave';
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t30_maker', 'T30 Maker') RETURNING id INTO v_r_maker;
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t30_checker', 'T30 Checker') RETURNING id INTO v_r_check;
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t30_viewer', 'T30 Viewer') RETURNING id INTO v_r_view;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  VALUES (v_r_maker, v_leave, true, true);
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_approve)
  VALUES (v_r_check, v_leave, true, true);
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  VALUES (v_r_view, v_leave, true);

  -- Checker role may approve up to Tk 5,00,000 (50,000,000 poisha).
  INSERT INTO hr.approval_rules (resource_id, action, max_amount_poisha, approver_role_id)
  VALUES (v_leave, 'create', 50000000, v_r_check);

  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t30_maker', 'T30 Maker', '$argon2id$t30', v_branch) RETURNING id INTO v_maker;
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t30_checker', 'T30 Checker', '$argon2id$t30', v_branch) RETURNING id INTO v_checker;
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t30_viewer', 'T30 Viewer', '$argon2id$t30', v_branch) RETURNING id INTO v_viewer;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_maker,   v_r_maker, 'office_tree', v_branch),
         (v_maker,   v_r_check, 'office_tree', v_branch),   -- maker could approve others' requests
         (v_checker, v_r_check, 'office_tree', v_branch),
         (v_viewer,  v_r_view,  'office_tree', v_branch);

  -- The maker files two requests.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.approval_requests (resource_id, action, payload, amount_poisha, office_id, maker_user_id)
  VALUES (v_leave, 'create', '{"test": "t30 big"}', 70000000, v_branch, v_maker) RETURNING id INTO v_big;
  INSERT INTO hr.approval_requests (resource_id, action, payload, amount_poisha, office_id, maker_user_id)
  VALUES (v_leave, 'create', '{"test": "t30 small"}', 10000000, v_branch, v_maker) RETURNING id INTO v_small;

  -- 1. Maker approves own request: rejected by the CHECK constraint.
  v_state := NULL;
  BEGIN
    UPDATE hr.approval_requests SET status = 'approved', checker_user_id = v_maker WHERE id = v_small;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't30_maker_checker failed: the maker approved their own request';
  ELSIF v_state <> '23514' OR v_con IS DISTINCT FROM 'approval_requests_maker_checker_ck' THEN
    RAISE EXCEPTION 't30_maker_checker failed: own approval expected 23514 from approval_requests_maker_checker_ck, got % (%): %', v_state, v_con, v_msg;
  END IF;

  -- 2. Checker without approve permission: the request is not visible, nothing changes.
  PERFORM set_config('app.user_id', v_viewer::text, true);
  UPDATE hr.approval_requests SET status = 'approved', checker_user_id = v_viewer WHERE id = v_small;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT status INTO v_status FROM hr.approval_requests WHERE id = v_small;
  IF v_rows <> 0 OR v_status <> 'pending' THEN
    RAISE EXCEPTION 't30_maker_checker failed: a checker without approve permission updated % row(s); status is %', v_rows, v_status;
  END IF;

  -- 3. Over-limit amount.
  PERFORM set_config('app.user_id', v_checker::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.approval_requests SET status = 'approved', checker_user_id = v_checker WHERE id = v_big;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't30_maker_checker failed: Tk 7,00,000 was approved against a Tk 5,00,000 rule';
  ELSIF v_state <> '23514' OR position('approval rule' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't30_maker_checker failed: over-limit approval expected 23514 about the approval rule, got %: %', v_state, v_msg;
  END IF;

  -- 4. Valid approval sets decided_at.
  UPDATE hr.approval_requests SET status = 'approved', checker_user_id = v_checker WHERE id = v_small;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  SELECT status, decided_at INTO v_status, v_decided FROM hr.approval_requests WHERE id = v_small;
  IF v_rows <> 1 OR v_status <> 'approved' OR v_decided IS NULL THEN
    RAISE EXCEPTION 't30_maker_checker failed: valid approval gave % row(s), status %, decided_at %', v_rows, v_status, v_decided;
  END IF;

  -- 5. A decided request cannot change.
  v_state := NULL;
  BEGIN
    UPDATE hr.approval_requests SET status = 'rejected' WHERE id = v_small;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't30_maker_checker failed: a decided request was changed';
  ELSIF v_state <> '23514' OR position('cannot change' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't30_maker_checker failed: changing a decided request expected 23514 cannot change, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't30_maker_checker failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't30_maker_checker failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t30_maker_checker
