-- t100_promotion_fix: an employee on basic 3023000 (grade 11 top step) promoted to
-- Officer (default grade 9) gets a draft at step 8, 3099000, from joined_on; the joined
-- order is listed in hr.v_joined_promotions_without_fixation until the fixation exists;
-- a promotion to a designation with no default grade raises a clear error (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't100_promotion_fix';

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
  v_g11     uuid;
  v_top     record;
  v_cashier uuid;
  v_c_post  uuid;
  v_so_post uuid;
  v_emp     uuid[] := '{}';
  v_order   uuid[] := '{}';
  v_id      uuid;
  v_row     hr.pay_fixations%ROWTYPE;
  v_grade   smallint;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't100_promotion_fix failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T100-HO', 'T100 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T100-DV', 'T100 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T100-ZN', 'T100 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T100-BR', 'T100 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t100_maker', 'T100 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code <> 'employee_records', false
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation', 'promotions');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t100_maker', 'T100 Maker', '$argon2id$t100') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  SELECT g.id INTO v_g11 FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = 11;
  SELECT st.step_no, st.basic_poisha INTO v_top FROM hr.pay_grade_steps st
   WHERE st.pay_grade_id = v_g11 ORDER BY st.step_no DESC LIMIT 1;
  IF v_top.basic_poisha <> 3023000 THEN
    RAISE EXCEPTION 't100_promotion_fix failed: grade 11 top step basic is %, expected 3023000', v_top.basic_poisha;
  END IF;
  SELECT id INTO v_cashier FROM hr.designations WHERE desig_code = 'cashier';
  SELECT id INTO v_c_post  FROM hr.posts WHERE post_code = 'cashier';
  SELECT id INTO v_so_post FROM hr.posts WHERE post_code = 'second_officer';

  -- Two cashiers on grade 11 top step since 2015-01-01.
  FOR i IN 1..2 LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T100-' || i, '100' || i, '1975-01-01', 'ssc', 'male', '2000-01-01', v_branch) RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    VALUES (v_id, v_branch, v_cashier, v_c_post, 'appointment', '2000-01-01');
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2000-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    VALUES (v_emp[i], v_g11, v_top.step_no, v_top.basic_poisha, 'initial', '2015-01-01') RETURNING id INTO v_id;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;

    -- Promotion: 1 to Officer (grade 9), 2 to Programmer (no default grade); same branch.
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.promotion_orders (order_no, order_date, employee_id, to_designation_id, to_post_id,
                                     to_office_id, promotion_effective_date)
    SELECT 'T100-PR-' || i, '2026-02-15', v_emp[i], d.id, v_so_post, v_branch, '2026-02-15'
      FROM hr.designations d WHERE d.desig_code = CASE i WHEN 1 THEN 'officer' ELSE 'programmer' END
    RETURNING id INTO v_id;
    v_order := v_order || v_id;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.promotion_orders SET status = 'issued' WHERE id = v_id;
    UPDATE hr.promotion_orders SET status = 'joined', joined_on = '2026-03-01' WHERE id = v_id;
  END LOOP;

  -- Listed while no fixation exists.
  PERFORM set_config('app.user_id', v_maker::text, true);
  IF NOT EXISTS (SELECT 1 FROM hr.v_joined_promotions_without_fixation v WHERE v.promotion_order_id = v_order[1]) THEN
    RAISE EXCEPTION 't100_promotion_fix failed: the joined promotion is not listed before its fixation';
  END IF;

  v_id := hr.propose_promotion_fixation(v_order[1]);
  SELECT * INTO v_row FROM hr.pay_fixations WHERE id = v_id;
  SELECT g.grade_no INTO v_grade FROM hr.pay_grades g WHERE g.id = v_row.pay_grade_id;
  IF v_row.status <> 'draft' OR v_grade <> 9 OR v_row.step_no <> 8 OR v_row.basic_poisha <> 3099000
     OR v_row.personal_pay_poisha <> 0 OR v_row.fixation_kind <> 'promotion'
     OR v_row.effective_from <> DATE '2026-03-01' OR v_row.source_promotion_order_id IS DISTINCT FROM v_order[1] THEN
    RAISE EXCEPTION 't100_promotion_fix failed: promotion fixation is % grade % step % basic % personal % kind % from %',
      v_row.status, v_grade, v_row.step_no, v_row.basic_poisha, v_row.personal_pay_poisha, v_row.fixation_kind,
      v_row.effective_from;
  END IF;
  IF EXISTS (SELECT 1 FROM hr.v_joined_promotions_without_fixation v WHERE v.promotion_order_id = v_order[1]) THEN
    RAISE EXCEPTION 't100_promotion_fix failed: the promotion is still listed after its fixation was proposed';
  END IF;

  -- No default grade.
  v_state := NULL;
  BEGIN
    PERFORM hr.propose_promotion_fixation(v_order[2]);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't100_promotion_fix failed: a promotion to a designation with no default grade was fixed';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%has no default grade%' THEN
    RAISE EXCEPTION 't100_promotion_fix failed: no default grade expected 23514 with a clear message, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't100_promotion_fix failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't100_promotion_fix failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t100_promotion_fix
