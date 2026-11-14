-- t95_missing: v_missing_nominees lists active employee P (no verified PF declaration)
-- with scheme pf, and does not list active employee Q, who has verified pf, pension and
-- gratuity declarations.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't95_missing';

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
  v_p      uuid;
  v_q      uuid;
  v_id     uuid;
  v_decl   uuid;
  v_scheme record;
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't95_missing failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T95-HO', 'T95 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T95-DV', 'T95 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T95-ZN', 'T95 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T95-BR', 'T95 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t95_maker', 'T95 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'nominees', r.resource_code = 'nominees'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'nominees');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t95_maker', 'T95 Maker', '$argon2id$t95') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- P and Q: posted at the branch, status employed (kind active).
  FOR i IN 1..2 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T95-' || i, '9501', make_date(1980 + i, 1, 1), 'ssc', 'male', make_date(2005 + i, 1, 1), v_branch)
    RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', make_date(2005 + i, 1, 1)
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'so' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, make_date(2005 + i, 1, 1) FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF i = 1 THEN v_p := v_id; ELSE v_q := v_id; END IF;
  END LOOP;

  -- Q: verified pf, pension and gratuity declarations (maker submits, superadmin verifies).
  FOR v_scheme IN SELECT id FROM hr.nominee_schemes WHERE scheme_code IN ('pf', 'pension', 'gratuity') LOOP
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
    VALUES (v_q, v_scheme.id, '2020-01-01', '2020-01-01') RETURNING id INTO v_decl;
    INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind)
    VALUES (v_decl, 'T95 Wife', 'wife', '1984-01-01', 10000, 'nid');
    UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_decl;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.nominee_declarations SET status = 'verified' WHERE id = v_decl;
  END LOOP;

  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT count(*) INTO v_count FROM hr.v_missing_nominees WHERE employee_id = v_p AND scheme_code = 'pf';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't95_missing failed: P (no verified PF declaration) has % pf row(s) in v_missing_nominees, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.v_missing_nominees WHERE employee_id = v_q;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't95_missing failed: Q (all three required schemes verified) has % row(s) in v_missing_nominees, expected 0', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't95_missing failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't95_missing failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t95_missing
