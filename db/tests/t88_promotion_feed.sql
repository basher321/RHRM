-- t88_promotion_feed: acr_average over 5 final yearly ACRs (80, 85, 90, 95, 100)
-- returns 9000 and years_found 5; build_promotion_candidates fills acr_avg_x100; an
-- employee with only 3 final years gets has_full_acr false.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't88_promotion_feed';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_tpl    uuid;
  v_po     uuid;
  v_spo    uuid;
  v_mgr    uuid;
  v_emp    uuid[] := '{}';   -- 1 = X (5 years), 2 = Y (3 years), 3 = rater
  v_usr    uuid[] := '{}';
  v_id     uuid;
  v_acr    uuid;
  v_cycle  uuid;
  v_avg    record;
  v_cand   record;
  y        int;
  i        int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't88_promotion_feed failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T88-HO', 'T88 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T88-DV', 'T88 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T88-ZN', 'T88 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T88-BR', 'T88 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;
  SELECT id INTO v_tpl FROM hr.acr_form_templates WHERE template_code = 'officer_field_other_v1';
  SELECT id INTO v_po  FROM hr.designations WHERE desig_code = 'po';
  SELECT id INTO v_spo FROM hr.designations WHERE desig_code = 'spo';
  SELECT id INTO v_mgr FROM hr.posts WHERE post_code = 'manager';

  -- X and Y: PO since 2015, employed; the rater is a third employee.
  FOR i IN 1..3 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T88-' || i, '8800', make_date(1975 + i, 1, 1), 'ssc', 'male', '2005-01-01', v_branch)
    RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    VALUES (v_id, v_branch, v_po, v_mgr, 'appointment', '2015-01-01');
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2005-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
    VALUES ('t88_user_' || i, 'T88 User ' || i, '$argon2id$t88', v_id) RETURNING id INTO v_id;
    v_usr := v_usr || v_id;
  END LOOP;

  -- Final ACRs: X 2021-2025 with 320..400 per item (8000..10000); Y 2023-2025 with 360.
  FOR i IN 1..2 LOOP
    FOR y IN (CASE WHEN i = 1 THEN 2021 ELSE 2023 END)..2025 LOOP
      PERFORM set_config('app.user_id', v_sa::text, true);
      INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                           rater_employee_id, due_date)
      VALUES (v_emp[i], y, make_date(y, 1, 1), make_date(y, 12, 31), v_tpl, v_branch, v_emp[3], make_date(y + 1, 1, 31))
      RETURNING id INTO v_acr;
      PERFORM set_config('app.user_id', v_usr[i]::text, true);
      UPDATE hr.acrs SET status = 'self_submitted' WHERE id = v_acr;
      PERFORM set_config('app.user_id', v_usr[3]::text, true);
      INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
      SELECT v_acr, it.id, 'rater', CASE WHEN i = 1 THEN 320 + (y - 2021) * 20 ELSE 360 END
        FROM hr.acr_form_items it WHERE it.template_id = v_tpl;
      UPDATE hr.acrs SET status = 'rated' WHERE id = v_acr;
      PERFORM set_config('app.user_id', v_sa::text, true);
      UPDATE hr.acrs SET status = 'marks_checked' WHERE id = v_acr;
      PERFORM set_config('app.user_id', v_usr[i]::text, true);
      UPDATE hr.acrs SET status = 'accepted' WHERE id = v_acr;
      PERFORM set_config('app.user_id', v_sa::text, true);
      UPDATE hr.acrs SET status = 'final' WHERE id = v_acr;
    END LOOP;
  END LOOP;

  -- acr_average for X.
  SELECT * INTO v_avg FROM hr.acr_average(v_emp[1], '2026-06-01', 5);
  IF v_avg.avg_x100 IS DISTINCT FROM 9000 OR v_avg.years_found IS DISTINCT FROM 5
     OR v_avg.years_needed IS DISTINCT FROM 5 THEN
    RAISE EXCEPTION 't88_promotion_feed failed: acr_average gave (%, %, %), expected (9000, 5, 5)',
      v_avg.avg_x100, v_avg.years_found, v_avg.years_needed;
  END IF;

  -- Promotion cycle PO -> SPO, eligibility 2026-06-01.
  INSERT INTO hr.promotion_cycles (cycle_code, cycle_year, cycle_month, from_designation_id, to_designation_id,
                                   eligibility_date, min_years_in_designation, vacancies_count)
  VALUES ('t88-2026-06-spo', 2026, 6, v_po, v_spo, '2026-06-01', 3, 1) RETURNING id INTO v_cycle;
  UPDATE hr.promotion_cycles SET status = 'open' WHERE id = v_cycle;
  PERFORM hr.build_promotion_candidates(v_cycle);

  SELECT acr_avg_x100, acr_years_found, has_full_acr INTO v_cand
    FROM hr.promotion_candidates WHERE cycle_id = v_cycle AND employee_id = v_emp[1];
  IF NOT FOUND OR v_cand.acr_avg_x100 IS DISTINCT FROM 9000 OR v_cand.has_full_acr IS DISTINCT FROM true THEN
    RAISE EXCEPTION 't88_promotion_feed failed: candidate X has acr_avg_x100 % and has_full_acr %, expected 9000 and true',
      v_cand.acr_avg_x100, v_cand.has_full_acr;
  END IF;

  SELECT acr_avg_x100, acr_years_found, has_full_acr INTO v_cand
    FROM hr.promotion_candidates WHERE cycle_id = v_cycle AND employee_id = v_emp[2];
  IF NOT FOUND OR v_cand.acr_years_found IS DISTINCT FROM 3 OR v_cand.has_full_acr IS DISTINCT FROM false THEN
    RAISE EXCEPTION 't88_promotion_feed failed: candidate Y has % ACR years and has_full_acr %, expected 3 and false',
      v_cand.acr_years_found, v_cand.has_full_acr;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't88_promotion_feed failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't88_promotion_feed failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t88_promotion_feed
