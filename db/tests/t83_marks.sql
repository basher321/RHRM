-- t83_marks: marks above the item max fail (23514); rated with a missing item fails
-- (23514); the total uses hr > countersigner > rater per item; an HR row without a
-- reason fails (23514); an ACR of 25 items with raw 92 of 100 gives 9200.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't83_marks';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_tpl    uuid;
  v_emp    uuid[] := '{}';   -- 1 = employee A, 2 = rater, 3 = countersigner, 4 = employee B
  v_usr    uuid[] := '{}';
  v_id     uuid;
  v_acr    uuid;
  v_acr2   uuid;
  v_item1  uuid;
  v_item2  uuid;
  v_total  int;
  i        int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't83_marks failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T83-HO', 'T83 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T83-DV', 'T83 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T83-ZN', 'T83 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T83-BR', 'T83 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_tpl FROM hr.acr_form_templates WHERE template_code = 'officer_field_other_v1';
  SELECT id INTO v_item1 FROM hr.acr_form_items WHERE template_id = v_tpl AND item_code = 'discipline';
  SELECT id INTO v_item2 FROM hr.acr_form_items WHERE template_id = v_tpl AND item_code = 'judgement';

  FOR i IN 1..4 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T83-' || i, '8300', make_date(1970 + i * 4, 1, 1), 'ssc', 'male', make_date(1996 + i * 4, 1, 1), v_branch)
    RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
    VALUES ('t83_user_' || i, 'T83 User ' || i, '$argon2id$t83', v_id) RETURNING id INTO v_id;
    v_usr := v_usr || v_id;
  END LOOP;

  INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                       rater_employee_id, countersigner_employee_id, due_date)
  VALUES (v_emp[1], 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_emp[2], v_emp[3], '2026-01-31')
  RETURNING id INTO v_acr;
  PERFORM set_config('app.user_id', v_usr[1]::text, true);
  UPDATE hr.acrs SET status = 'self_submitted' WHERE id = v_acr;

  -- Marks above the item maximum (400).
  PERFORM set_config('app.user_id', v_usr[2]::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
    VALUES (v_acr, v_item1, 'rater', 450);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't83_marks failed: marks above the item maximum were accepted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't83_marks failed: marks above max expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- Rater marks 24 of 25 items, then tries to rate.
  INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
  SELECT v_acr, it.id, 'rater', 300 FROM hr.acr_form_items it
   WHERE it.template_id = v_tpl AND it.id <> v_item1;
  v_state := NULL;
  BEGIN
    UPDATE hr.acrs SET status = 'rated' WHERE id = v_acr;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't83_marks failed: rated was accepted with an unmarked item';
  ELSIF v_state <> '23514' OR position('not marked' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't83_marks failed: rating with a missing item expected 23514 about unmarked items, got %: %', v_state, v_msg;
  END IF;

  -- Complete the rater marks and rate.
  INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100) VALUES (v_acr, v_item1, 'rater', 300);
  UPDATE hr.acrs SET status = 'rated' WHERE id = v_acr;

  -- Countersigner: 320 everywhere, 400 on item 1.
  PERFORM set_config('app.user_id', v_usr[3]::text, true);
  INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
  SELECT v_acr, it.id, 'countersigner', CASE WHEN it.id = v_item1 THEN 400 ELSE 320 END
    FROM hr.acr_form_items it WHERE it.template_id = v_tpl;
  UPDATE hr.acrs SET status = 'countersigned' WHERE id = v_acr;

  -- HR correction without a reason.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100) VALUES (v_acr, v_item2, 'hr', 100);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't83_marks failed: an HR correction without a reason was accepted';
  ELSIF v_state <> '23514' OR position('reason' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't83_marks failed: HR row without reason expected 23514 about the reason, got %: %', v_state, v_msg;
  END IF;

  -- HR correction with a reason, then the marks check.
  INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100, reason)
  VALUES (v_acr, v_item2, 'hr', 100, 'T83 correction');
  UPDATE hr.acrs SET status = 'marks_checked' WHERE id = v_acr;

  -- item 1 = 400 (countersigner), item 2 = 100 (hr), 23 items x 320 (countersigner).
  SELECT total_score_x100 INTO v_total FROM hr.acrs WHERE id = v_acr;
  IF v_total IS DISTINCT FROM 7860 THEN
    RAISE EXCEPTION 't83_marks failed: total is %, expected 7860 (hr > countersigner > rater)', v_total;
  END IF;

  -- 25 items with 368 each (92 of 100) -> 9200.
  INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                       rater_employee_id, due_date)
  VALUES (v_emp[4], 2025, '2025-01-01', '2025-12-31', v_tpl, v_branch, v_emp[2], '2026-01-31')
  RETURNING id INTO v_acr2;
  PERFORM set_config('app.user_id', v_usr[4]::text, true);
  UPDATE hr.acrs SET status = 'self_submitted' WHERE id = v_acr2;
  PERFORM set_config('app.user_id', v_usr[2]::text, true);
  INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
  SELECT v_acr2, it.id, 'rater', 368 FROM hr.acr_form_items it WHERE it.template_id = v_tpl;
  UPDATE hr.acrs SET status = 'rated' WHERE id = v_acr2;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.acrs SET status = 'marks_checked' WHERE id = v_acr2;
  SELECT total_score_x100 INTO v_total FROM hr.acrs WHERE id = v_acr2;
  IF v_total IS DISTINCT FROM 9200 THEN
    RAISE EXCEPTION 't83_marks failed: raw 92 of 100 gave %, expected 9200', v_total;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't83_marks failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't83_marks failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t83_marks
