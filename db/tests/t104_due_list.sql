-- t104_due_list: hr.v_due_increments shows the next 1 July after today, the next step
-- and basic, and the eligibility note: 'eligible' (grade 9 step 3 -> step 4, 2548000),
-- 'at max' (grade 9 top step, no next step) and 'withheld' (an issued
-- withholding_increment of 10 from 2026-01-01).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't104_due_list';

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
  v_g9      uuid;
  v_emp     uuid[] := '{}';
  v_id      uuid;
  v_next    date;
  v_row     record;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't104_due_list failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T104-HO', 'T104 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T104-DV', 'T104 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T104-ZN', 'T104 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T104-BR', 'T104 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t104_maker', 'T104 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code <> 'employee_records', false
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'pay_fixation', 'disciplinary_cases');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t104_maker', 'T104 Maker', '$argon2id$t104') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  SELECT g.id INTO v_g9 FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = 9;

  -- 1 eligible (step 3), 2 at max (step 19), 3 withheld (step 3); all employed since 2010.
  FOR i IN 1..3 LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T104-' || i, '104' || i, '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    SELECT v_emp[i], v_g9, st.step_no, st.basic_poisha, 'initial', '2020-01-01'
      FROM hr.pay_grade_steps st
     WHERE st.pay_grade_id = v_g9 AND st.step_no = CASE i WHEN 2 THEN 19 ELSE 3 END
    RETURNING id INTO v_id;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;
  END LOOP;

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.punishments (order_no, order_date, employee_id, punishment_kind, effective_from,
                              increments_withheld)
  VALUES ('T104-PU-1', '2025-12-20', v_emp[3], 'withholding_increment', '2026-01-01', 10) RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.punishments SET status = 'issued' WHERE id = v_id;

  -- The next 1 July after today.
  v_next := make_date(extract(year FROM current_date)::int, 7, 1);
  IF v_next <= current_date THEN
    v_next := (v_next + interval '1 year')::date;
  END IF;

  PERFORM set_config('app.user_id', v_maker::text, true);
  SELECT * INTO v_row FROM hr.v_due_increments d WHERE d.employee_id = v_emp[1];
  IF v_row.employee_id IS NULL OR v_row.next_increment_date IS DISTINCT FROM v_next
     OR v_row.current_step_no IS DISTINCT FROM 3::smallint OR v_row.current_basic_poisha IS DISTINCT FROM 2426000::bigint
     OR v_row.next_step_no IS DISTINCT FROM 4::smallint OR v_row.next_basic_poisha IS DISTINCT FROM 2548000::bigint
     OR v_row.eligibility_note IS DISTINCT FROM 'eligible' THEN
    RAISE EXCEPTION 't104_due_list failed: eligible row is date % (expected %), step % -> %, basic %, note %',
      v_row.next_increment_date, v_next, v_row.current_step_no, v_row.next_step_no, v_row.next_basic_poisha,
      v_row.eligibility_note;
  END IF;

  SELECT * INTO v_row FROM hr.v_due_increments d WHERE d.employee_id = v_emp[2];
  IF v_row.employee_id IS NULL OR v_row.next_step_no IS NOT NULL OR v_row.eligibility_note IS DISTINCT FROM 'at max' THEN
    RAISE EXCEPTION 't104_due_list failed: top-step row has next step % and note %', v_row.next_step_no, v_row.eligibility_note;
  END IF;

  SELECT * INTO v_row FROM hr.v_due_increments d WHERE d.employee_id = v_emp[3];
  IF v_row.employee_id IS NULL OR v_row.eligibility_note IS DISTINCT FROM 'withheld' THEN
    RAISE EXCEPTION 't104_due_list failed: withheld row has note %', v_row.eligibility_note;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't104_due_list failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't104_due_list failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t104_due_list
