-- t92_versions: verifying a second PF declaration (from 2025-01-01) supersedes the first
-- (from 2020-01-01) with effective_to = 2025-01-01, the new effective_from: under '[)'
-- the old one's last day is 2024-12-31 (approved decision G3). current_nominees returns
-- the old set for 2024-06-01 and 2024-12-31 and the new set for 2025-06-01; a new
-- declaration starting on or before the current one's effective_from fails (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't92_versions';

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
  v_pf     uuid;
  v_d1     uuid;
  v_d2     uuid;
  v_old    hr.nominee_declarations%ROWTYPE;
  v_names  text[];
  v_try    date;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't92_versions failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T92-HO', 'T92 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T92-DV', 'T92 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T92-ZN', 'T92 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T92-BR', 'T92 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_pf FROM hr.nominee_schemes WHERE scheme_code = 'pf';

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t92_maker', 'T92 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'nominees', r.resource_code = 'nominees', r.resource_code = 'nominees'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'nominees');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t92_maker', 'T92 Maker', '$argon2id$t92') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T92-1', '9201', '1975-01-01', 'ssc', 'male', '2000-01-01', v_branch) RETURNING id INTO v_emp;

  -- D1: from 2020-01-01, wife 100%. Maker drafts and submits, superadmin verifies.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
  VALUES (v_emp, v_pf, '2019-12-01', '2020-01-01') RETURNING id INTO v_d1;
  INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind)
  VALUES (v_d1, 'T92 Wife', 'wife', '1978-01-01', 10000, 'nid');
  UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_d1;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.nominee_declarations SET status = 'verified' WHERE id = v_d1;

  -- D2: from 2025-01-01, son 100%.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
  VALUES (v_emp, v_pf, '2024-12-01', '2025-01-01') RETURNING id INTO v_d2;
  INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind)
  VALUES (v_d2, 'T92 Son', 'son', '2000-06-01', 10000, 'nid');
  UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_d2;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.nominee_declarations SET status = 'verified' WHERE id = v_d2;

  -- D1 is superseded and ends where D2 starts.
  SELECT * INTO v_old FROM hr.nominee_declarations WHERE id = v_d1;
  IF v_old.status IS DISTINCT FROM 'superseded' OR v_old.effective_to IS DISTINCT FROM DATE '2025-01-01' THEN
    RAISE EXCEPTION 't92_versions failed: the first declaration is % with effective_to %, expected superseded and 2025-01-01',
      v_old.status, v_old.effective_to;
  END IF;

  -- current_nominees before, on the last old day, and after.
  SELECT array_agg(name_en ORDER BY name_en) INTO v_names FROM hr.current_nominees(v_emp, 'pf', '2024-06-01');
  IF v_names IS DISTINCT FROM ARRAY['T92 Wife'] THEN
    RAISE EXCEPTION 't92_versions failed: current_nominees on 2024-06-01 gives %, expected the old set (T92 Wife)', v_names;
  END IF;
  SELECT array_agg(name_en ORDER BY name_en) INTO v_names FROM hr.current_nominees(v_emp, 'pf', '2024-12-31');
  IF v_names IS DISTINCT FROM ARRAY['T92 Wife'] THEN
    RAISE EXCEPTION 't92_versions failed: current_nominees on 2024-12-31 gives %, expected the old set (T92 Wife)', v_names;
  END IF;
  SELECT array_agg(name_en ORDER BY name_en) INTO v_names FROM hr.current_nominees(v_emp, 'pf', '2025-06-01');
  IF v_names IS DISTINCT FROM ARRAY['T92 Son'] THEN
    RAISE EXCEPTION 't92_versions failed: current_nominees on 2025-06-01 gives %, expected the new set (T92 Son)', v_names;
  END IF;

  -- A new declaration starting before, or on, the current one's effective_from fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  FOREACH v_try IN ARRAY ARRAY[DATE '2024-12-31', DATE '2025-01-01'] LOOP
    v_state := NULL;
    BEGIN
      INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
      VALUES (v_emp, v_pf, '2024-11-01', v_try);
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
    END;
    IF v_state IS NULL THEN
      RAISE EXCEPTION 't92_versions failed: a declaration starting % (current one starts 2025-01-01) was accepted', v_try;
    ELSIF v_state <> '23514' THEN
      RAISE EXCEPTION 't92_versions failed: a declaration starting % expected check_violation (23514), got %: %',
        v_try, v_state, v_msg;
    END IF;
  END LOOP;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't92_versions failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't92_versions failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t92_versions
