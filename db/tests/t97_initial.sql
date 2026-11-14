-- t97_initial: hr.propose_initial_fixation (grade 9, step 1) creates a draft of
-- 2200000 poisha from the joining date; after it is issued a second proposal fails
-- (23514 "already has an issued pay fixation").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't97_initial';

DO $$
DECLARE
  v_sa     uuid;
  v_maker  uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_id     uuid;
  v_row    hr.pay_fixations%ROWTYPE;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't97_initial failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T97-HO', 'T97 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T97-DV', 'T97 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T97-ZN', 'T97 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T97-BR', 'T97 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t97_maker', 'T97 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'pay_fixation', r.resource_code = 'pay_fixation', false
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t97_maker', 'T97 Maker', '$argon2id$t97') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T97-1', '9701', '1992-03-01', 'ssc', 'female', '2019-03-10', v_branch) RETURNING id INTO v_emp;

  PERFORM set_config('app.user_id', v_maker::text, true);
  v_id := hr.propose_initial_fixation(v_emp, 9::smallint, 1::smallint);
  SELECT * INTO v_row FROM hr.pay_fixations WHERE id = v_id;
  IF v_row.status IS DISTINCT FROM 'draft' OR v_row.basic_poisha IS DISTINCT FROM 2200000::bigint
     OR v_row.step_no IS DISTINCT FROM 1::smallint OR v_row.fixation_kind IS DISTINCT FROM 'initial'
     OR v_row.effective_from IS DISTINCT FROM DATE '2019-03-10' THEN
    RAISE EXCEPTION 't97_initial failed: proposal gave status %, basic %, step %, kind %, from %',
      v_row.status, v_row.basic_poisha, v_row.step_no, v_row.fixation_kind, v_row.effective_from;
  END IF;

  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;

  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    PERFORM hr.propose_initial_fixation(v_emp, 9::smallint, 2::smallint, '2019-04-01');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't97_initial failed: a second initial proposal after issue was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%already has an issued pay fixation%' THEN
    RAISE EXCEPTION 't97_initial failed: second proposal expected 23514 "already has an issued pay fixation", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't97_initial failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't97_initial failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t97_initial
