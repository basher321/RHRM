-- t87_due_lists: among this test's ACRs, v_acr_not_filled lists exactly the requested
-- one that is past due, and v_acr_evaluation_due lists exactly the self_submitted one
-- (waiting for the rater, by name) and the rated one with a countersigner (waiting for
-- the countersigner, by name).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't87_due_lists';

DO $$
DECLARE
  v_sa      uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_tpl     uuid;
  v_emp     uuid[] := '{}';   -- 1..5 = employees A..E (E = rated without countersigner), 6 = rater, 7 = countersigner
  v_usr     uuid[] := '{}';
  v_id      uuid;
  v_acr     uuid[] := '{}';
  v_ids     uuid[];
  v_got     text[];
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't87_due_lists failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T87-HO', 'T87 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T87-DV', 'T87 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T87-ZN', 'T87 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T87-BR', 'T87 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_tpl FROM hr.acr_form_templates WHERE template_code = 'officer_field_other_v1';

  FOR i IN 1..7 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T87-' || i, '8700', make_date(1965 + i * 3, 1, 1), 'ssc', 'male', make_date(1990 + i * 3, 1, 1), v_branch)
    RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
    VALUES (v_id, 'T87 Person ' || i, 'T87 Father', 'T87 Mother', make_date(1965 + i * 3, 1, 1));
    INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
    VALUES ('t87_user_' || i, 'T87 User ' || i, '$argon2id$t87', v_id) RETURNING id INTO v_id;
    v_usr := v_usr || v_id;
  END LOOP;

  -- A: requested, due yesterday. B: requested, due tomorrow.
  INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                       rater_employee_id, countersigner_employee_id, due_date)
  VALUES (v_emp[1], 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_emp[6], v_emp[7], current_date - 1)
  RETURNING id INTO v_id;
  v_acr := v_acr || v_id;
  INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                       rater_employee_id, countersigner_employee_id, due_date)
  VALUES (v_emp[2], 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_emp[6], v_emp[7], current_date + 1)
  RETURNING id INTO v_id;
  v_acr := v_acr || v_id;
  -- C: self_submitted. D: rated with a countersigner. E: rated without one.
  FOR i IN 3..5 LOOP
    INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                         rater_employee_id, countersigner_employee_id, due_date)
    VALUES (v_emp[i], 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_emp[6],
            CASE WHEN i = 5 THEN NULL ELSE v_emp[7] END, current_date + 30)
    RETURNING id INTO v_id;
    v_acr := v_acr || v_id;
    PERFORM set_config('app.user_id', v_usr[i]::text, true);
    UPDATE hr.acrs SET status = 'self_submitted' WHERE id = v_id;
    IF i IN (4, 5) THEN
      PERFORM set_config('app.user_id', v_usr[6]::text, true);
      INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
      SELECT v_id, it.id, 'rater', 300 FROM hr.acr_form_items it WHERE it.template_id = v_tpl;
      UPDATE hr.acrs SET status = 'rated' WHERE id = v_id;
    END IF;
    PERFORM set_config('app.user_id', v_sa::text, true);
  END LOOP;

  -- Not filled: exactly A.
  SELECT array_agg(acr_id ORDER BY acr_id) INTO v_ids
    FROM hr.v_acr_not_filled WHERE acr_id = ANY (v_acr);
  IF v_ids IS DISTINCT FROM ARRAY[v_acr[1]] THEN
    RAISE EXCEPTION 't87_due_lists failed: v_acr_not_filled lists % test ACR(s), expected only A', coalesce(cardinality(v_ids), 0);
  END IF;

  -- Evaluation due: exactly C (rater) and D (countersigner), naming who they wait for.
  SELECT array_agg(format('%s:%s:%s', array_position(v_acr, e.acr_id), e.waiting_for_role, e.waiting_for_name_en)
                   ORDER BY array_position(v_acr, e.acr_id))
    INTO v_got
    FROM hr.v_acr_evaluation_due e WHERE e.acr_id = ANY (v_acr);
  IF v_got IS DISTINCT FROM ARRAY['3:rater:T87 Person 6', '4:countersigner:T87 Person 7'] THEN
    RAISE EXCEPTION 't87_due_lists failed: v_acr_evaluation_due gives %, expected C waiting for the rater and D for the countersigner', v_got;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't87_due_lists failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't87_due_lists failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t87_due_lists
