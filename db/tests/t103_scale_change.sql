-- t103_scale_change: with a test pay scale (grade 9) and mappings from the current
-- scale's grade 9 steps 1 and 2, hr.propose_pay_scale_change creates one draft
-- national_pay_scale batch with 2 draft fixations (mapped to the new scale's steps) and
-- reports 'no_mapping' (and creates nothing) for the employee on step 3.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't103_scale_change';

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
  v_cur     uuid;
  v_g9      uuid;
  v_new     uuid;
  v_ng9     uuid;
  v_emp     uuid[] := '{}';
  v_id      uuid;
  v_out     text[];
  v_batch   hr.pay_fixation_batches%ROWTYPE;
  v_count   int;
  v_basic   bigint;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't103_scale_change failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T103-HO', 'T103 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T103-DV', 'T103 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T103-ZN', 'T103 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T103-BR', 'T103 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t103_maker', 'T103 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'pay_fixation', r.resource_code = 'pay_fixation', false
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t103_maker', 'T103 Maker', '$argon2id$t103') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  SELECT s.id, g.id INTO v_cur, v_g9 FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = 9;

  -- Test scale with grade 9: Tk 30,000 to Tk 60,000, 5% steps.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t103_scale', 'T103 Pay Scale', '2027-07-01', 500, 1000) RETURNING id INTO v_new;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_new, 9, 3000000, 6000000) RETURNING id INTO v_ng9;
  PERFORM hr.generate_grade_steps(v_ng9);

  -- Three employees on current grade 9 steps 1, 2 and 3 since 2024-01-01.
  FOR i IN 1..3 LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T103-' || i, '103' || i, '1995-01-01', 'ssc', 'female', '2024-01-01', v_branch) RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2024-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    SELECT v_emp[i], v_g9, i, st.basic_poisha, 'initial', '2024-01-01'
      FROM hr.pay_grade_steps st WHERE st.pay_grade_id = v_g9 AND st.step_no = i
    RETURNING id INTO v_id;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;
  END LOOP;

  -- Mappings: step 1 -> new step 1, step 2 -> new step 2 (none for step 3).
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_scale_mappings (from_scale_id, from_grade_no, from_step_no, to_scale_id, to_grade_no, to_step_no)
  VALUES (v_cur, 9, 1, v_new, 9, 1), (v_cur, 9, 2, v_new, 9, 2);

  SELECT array_agg(x.outcome ORDER BY array_position(v_emp, x.employee_id)) INTO v_out
    FROM hr.propose_pay_scale_change(v_new, '2027-07-01') x
   WHERE x.employee_id = ANY (v_emp);
  IF v_out IS DISTINCT FROM ARRAY['mapped', 'mapped', 'no_mapping'] THEN
    RAISE EXCEPTION 't103_scale_change failed: outcomes are %, expected {mapped,mapped,no_mapping}', v_out;
  END IF;

  SELECT * INTO v_batch FROM hr.pay_fixation_batches
   WHERE batch_kind = 'national_pay_scale' AND run_date = '2027-07-01' AND batch_code LIKE 'NPS-T103_SCALE-%';
  IF v_batch.id IS NULL OR v_batch.status <> 'draft' THEN
    RAISE EXCEPTION 't103_scale_change failed: no draft national_pay_scale batch was created';
  END IF;
  SELECT count(*) INTO v_count FROM hr.pay_fixations f
   WHERE f.batch_id = v_batch.id AND f.status = 'draft' AND f.employee_id = ANY (v_emp)
     AND f.fixation_kind = 'national_pay_scale' AND f.pay_grade_id = v_ng9 AND f.effective_from = '2027-07-01';
  IF v_count <> 2 THEN
    RAISE EXCEPTION 't103_scale_change failed: % draft fixations in the new scale, expected 2', v_count;
  END IF;
  IF EXISTS (SELECT 1 FROM hr.pay_fixations f WHERE f.batch_id = v_batch.id AND f.employee_id = v_emp[3]) THEN
    RAISE EXCEPTION 't103_scale_change failed: a fixation was created for the unmapped employee';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't103_scale_change failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't103_scale_change failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t103_scale_change
