-- t170_access: employees S and A at a branch of zone A, B at a branch of zone B. S has a
-- PRL sanction and their own welfare application; A has a welfare application; A and B
-- have retirement cases. A self-service user linked to S sees S's sanction and welfare
-- application and no other employee's sanction, application or case; a zone user
-- (superannuation view, office tree of zone A) sees A's case and not B's; a branch user
-- with welfare_fund view (office tree of branch A) sees no fund ledger rows, while an
-- all-offices user sees them.
-- Needs step 17 (hr.observation_persons is read when a case is calculated).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't170_access';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_self    uuid;
  v_zoneu   uuid;
  v_branchu uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone_a  uuid;
  v_zone_b  uuid;
  v_br_a    uuid;
  v_br_b    uuid;
  v_es      uuid;
  v_ea      uuid;
  v_eb      uuid;
  v_id      uuid;
  v_scale   uuid;
  v_grade   uuid;
  v_fix     uuid;
  v_sep     uuid;
  v_case_a  uuid;
  v_case_b  uuid;
  v_scheme  uuid;
  v_from    date;
  v_count   integer;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't170_access failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T170-HO', 'T170 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T170-DV', 'T170 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T170-ZA', 'T170 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T170-ZB', 'T170 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T170-BA', 'T170 Branch A', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T170-BB', 'T170 Branch B', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  UPDATE hr.pension_service_slabs SET effective_to = effective_from + 1 WHERE effective_to IS NULL;
  SELECT coalesce(max(effective_to), DATE '2000-01-01') INTO v_from FROM hr.pension_service_slabs;
  INSERT INTO hr.pension_service_slabs (min_years, max_years, gross_pension_bps, is_provisional, effective_from)
  VALUES (25, NULL, 9000, false, v_from);

  -- Maker for separations and pay: view/create on service_events and pay_fixation, view
  -- on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t170_maker', 'T170 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records'
    FROM hr.resources r2 WHERE r2.resource_code IN ('employee_records', 'service_events', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t170_maker', 'T170 Maker', '$argon2id$t170m') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t170_scale', 'T170 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 5000000, 5000000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);

  -- S (born 1968-01-10) and A at branch A, B at branch B; A and B joined 1995 and
  -- resign from 2026-07-01 with basic 5000000.
  FOR r IN SELECT * FROM (VALUES ('S', 1), ('A', 2), ('B', 3)) AS t (tag, n) ORDER BY n LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T170-' || r.tag, '170' || r.n, CASE r.tag WHEN 'S' THEN DATE '1968-01-10' ELSE DATE '1975-01-01' END,
            'ssc', 'male', '1995-01-01', CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END)
    RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END, d.id, p.id, 'appointment', '1995-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '1995-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF r.tag <> 'S' THEN
      PERFORM set_config('app.user_id', v_maker::text, true);
      INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
      VALUES (v_id, v_grade, 1, 5000000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
      INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, reason)
      VALUES ('2026-06-15', v_id, 'resigned', '2026-07-01', 'T170 separation') RETURNING id INTO v_sep;
      PERFORM set_config('app.user_id', v_sa::text, true);
      UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;
      UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
    END IF;
    CASE r.tag WHEN 'S' THEN v_es := v_id; WHEN 'A' THEN v_ea := v_id; ELSE v_eb := v_id; END CASE;
  END LOOP;

  -- Superadmin: cases for A and B, a PRL sanction for S, a welfare application for A, a
  -- test scholarship scheme and a fund ledger opening.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_case_a := hr.propose_retirement_case(v_ea, 'retirement', v_br_a);
  v_case_b := hr.propose_retirement_case(v_eb, 'retirement', v_br_b);
  INSERT INTO hr.prl_sanctions (employee_id, despatch_date, prl_from, prl_to)
  VALUES (v_es, '2026-11-01', '2027-01-10', '2028-01-09');
  INSERT INTO hr.welfare_schemes (scheme_code, name_en, scheme_kind, amount_poisha)
  VALUES ('t170_scholarship', 'T170 Scholarship', 'scholarship', 500000) RETURNING id INTO v_scheme;
  INSERT INTO hr.welfare_applications (employee_id, scheme_id, beneficiary_name, beneficiary_relation,
                                       exam_year, gpa_x100, amount_poisha)
  VALUES (v_ea, v_scheme, 'T170 Son of A', 'son', 2025, 500, 500000);
  INSERT INTO hr.welfare_fund_ledger (entry_date, entry_kind, entry_side, amount_poisha, remarks)
  VALUES ('2026-01-01', 'opening', 'credit', 1000000, 'T170 opening');

  -- Users.
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t170_self', 'T170 Employee', '$argon2id$t170s', v_es) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t170_zone', 'T170 Zone Viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, res.id, true FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'superannuation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t170_zone', 'T170 Zone User', '$argon2id$t170z') RETURNING id INTO v_zoneu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_zoneu, v_role, 'office_tree', v_zone_a);

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t170_branch', 'T170 Branch Welfare Viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, res.id, true FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'welfare_fund');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t170_branch', 'T170 Branch User', '$argon2id$t170b') RETURNING id INTO v_branchu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_branchu, v_role, 'office_tree', v_br_a);

  -- Self-service: submits own application; sees own sanction and application only.
  PERFORM set_config('app.user_id', v_self::text, true);
  INSERT INTO hr.welfare_applications (employee_id, scheme_id, beneficiary_name, beneficiary_relation,
                                       exam_year, gpa_x100, amount_poisha)
  VALUES (v_es, v_scheme, 'T170 Daughter of S', 'daughter', 2025, 450, 500000);
  SELECT count(*) INTO v_count FROM hr.welfare_applications WHERE employee_id = v_es;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't170_access failed: the self-service user sees % own welfare applications, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.welfare_applications WHERE employee_id <> v_es;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't170_access failed: the self-service user sees % welfare applications of others', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.prl_sanctions WHERE employee_id = v_es;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't170_access failed: the self-service user sees % own PRL sanctions, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.prl_sanctions WHERE employee_id <> v_es;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't170_access failed: the self-service user sees % PRL sanctions of others', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.retirement_cases WHERE employee_id <> v_es;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't170_access failed: the self-service user sees % retirement cases of others', v_count;
  END IF;

  -- Zone A user: A's case, not B's.
  PERFORM set_config('app.user_id', v_zoneu::text, true);
  SELECT count(*) INTO v_count FROM hr.retirement_cases WHERE id = v_case_a;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't170_access failed: the zone user does not see the zone A case';
  END IF;
  SELECT count(*) INTO v_count FROM hr.retirement_cases WHERE id = v_case_b;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't170_access failed: the zone user sees the zone B case';
  END IF;
  SELECT count(*) INTO v_count FROM hr.v_gratuity_register WHERE case_id IN (v_case_a, v_case_b);
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't170_access failed: the zone user sees % rows of the two cases in v_gratuity_register, expected 1', v_count;
  END IF;

  -- Branch welfare viewer: no fund ledger rows; an all-offices user sees them.
  PERFORM set_config('app.user_id', v_branchu::text, true);
  SELECT count(*) INTO v_count FROM hr.welfare_fund_ledger;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't170_access failed: the branch user sees % welfare fund ledger rows, expected 0', v_count;
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT count(*) INTO v_count FROM hr.welfare_fund_ledger WHERE remarks = 'T170 opening';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't170_access failed: the all-offices user sees % T170 ledger rows, expected 1', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't170_access failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't170_access failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t170_access
