-- 110_sample_acrs.sql
-- SAMPLE ACRs for sample employees, in different statuses. Development data only.
--
-- The ACR workflow recognises the employee, rater and countersigner through users
-- linked to employees, so this file adds 5 DISABLED sample users (no password, cannot
-- sign in) linked to:
--   SMP-E-018, SMP-E-022, SMP-E-027 (appraisees), SMP-E-017 (rater),
--   SMP-E-011 (countersigner).
-- HR steps use sample_hr_maker (create, marks check) and sample_hr_checker (final).
--
--   SMP-E-018: final ACRs for 2021-2025 (rater marks 300..380 per item, countersigner
--              +10, so totals 7750..9750).
--   SMP-E-022: 2026 ACR, self_submitted (waiting for the rater).
--   SMP-E-027: 2026 ACR, rated (waiting for the countersigner).
--   SMP-E-025: 2026 ACR, requested, due 2026-03-31 (not filled, overdue).
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105 and 107.
-- Safe to run more than once: a user with the same username, or a non-cancelled ACR
-- for the same employee and year, is skipped.

BEGIN;

INSERT INTO hr.app_users (username, display_name, status, must_change_password, employee_id)
SELECT v.username, v.display_name, 'disabled', true, e.id
  FROM (VALUES
    ('sample_acr_e018', 'Sample ACR user (SMP-E-018)', 'SMP-E-018'),
    ('sample_acr_e022', 'Sample ACR user (SMP-E-022)', 'SMP-E-022'),
    ('sample_acr_e027', 'Sample ACR user (SMP-E-027)', 'SMP-E-027'),
    ('sample_acr_e017', 'Sample ACR rater (SMP-E-017)', 'SMP-E-017'),
    ('sample_acr_e011', 'Sample ACR countersigner (SMP-E-011)', 'SMP-E-011')
  ) AS v (username, display_name, employee_no)
  JOIN hr.employees e ON e.employee_no = v.employee_no
 WHERE NOT EXISTS (SELECT 1 FROM hr.app_users u WHERE u.username = v.username)
   AND NOT EXISTS (SELECT 1 FROM hr.app_users u WHERE u.employee_id = e.id);

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  u_e018    uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_acr_e018');
  u_e022    uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_acr_e022');
  u_e027    uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_acr_e027');
  u_rater   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_acr_e017');
  u_cs      uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_acr_e011');
  v_e017    uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-017');
  v_e011    uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-011');
  v_t_off   uuid := (SELECT id FROM hr.acr_form_templates WHERE template_code = 'officer_field_other_v1');
  v_t_staff uuid := (SELECT id FROM hr.acr_form_templates WHERE template_code = 'staff_field_v1');
  v_emp     hr.employees%ROWTYPE;
  v_acr     uuid;
  y         int;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL OR u_e018 IS NULL OR u_rater IS NULL OR u_cs IS NULL
     OR v_t_off IS NULL THEN
    RAISE EXCEPTION '110_sample_acrs: sample users, employees or ACR templates are missing (run the seeds, 105 and 107 first)';
  END IF;

  -- SMP-E-018: final ACRs 2021-2025 ---------------------------------------------------
  SELECT * INTO v_emp FROM hr.employees WHERE employee_no = 'SMP-E-018';
  FOR y IN 2021..2025 LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.acrs a
                           WHERE a.employee_id = v_emp.id AND a.acr_year = y AND a.status <> 'cancelled');

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                         rater_employee_id, countersigner_employee_id, due_date)
    VALUES (v_emp.id, y, make_date(y, 1, 1), make_date(y, 12, 31), v_t_off, v_emp.current_office_id,
            v_e017, v_e011, make_date(y + 1, 1, 31))
    RETURNING id INTO v_acr;

    PERFORM set_config('app.user_id', u_e018::text, true);
    UPDATE hr.acrs SET status = 'self_submitted' WHERE id = v_acr;

    PERFORM set_config('app.user_id', u_rater::text, true);
    INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
    SELECT v_acr, i.id, 'rater', 300 + (y - 2021) * 20
      FROM hr.acr_form_items i WHERE i.template_id = v_t_off;
    UPDATE hr.acrs SET status = 'rated', rater_comment = 'Sample rating' WHERE id = v_acr;

    PERFORM set_config('app.user_id', u_cs::text, true);
    INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
    SELECT v_acr, i.id, 'countersigner', 310 + (y - 2021) * 20
      FROM hr.acr_form_items i WHERE i.template_id = v_t_off;
    UPDATE hr.acrs SET status = 'countersigned', countersigner_comment = 'Sample countersigning'
     WHERE id = v_acr;

    PERFORM set_config('app.user_id', v_maker::text, true);
    UPDATE hr.acrs SET status = 'marks_checked' WHERE id = v_acr;

    PERFORM set_config('app.user_id', u_e018::text, true);
    UPDATE hr.acrs SET status = 'accepted' WHERE id = v_acr;

    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.acrs SET status = 'final' WHERE id = v_acr;
  END LOOP;

  -- SMP-E-022: 2026, self_submitted -----------------------------------------------------
  SELECT * INTO v_emp FROM hr.employees WHERE employee_no = 'SMP-E-022';
  IF NOT EXISTS (SELECT 1 FROM hr.acrs a
                  WHERE a.employee_id = v_emp.id AND a.acr_year = 2026 AND a.status <> 'cancelled') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                         rater_employee_id, countersigner_employee_id, due_date)
    VALUES (v_emp.id, 2026, '2026-01-01', '2026-12-31', v_t_off, v_emp.current_office_id,
            v_e017, v_e011, '2027-01-31')
    RETURNING id INTO v_acr;
    PERFORM set_config('app.user_id', u_e022::text, true);
    UPDATE hr.acrs SET self_data = '{"sample": "self part of SMP-E-022"}' WHERE id = v_acr;
    UPDATE hr.acrs SET status = 'self_submitted' WHERE id = v_acr;
  END IF;

  -- SMP-E-027: 2026, rated, waiting for the countersigner ---------------------------
  SELECT * INTO v_emp FROM hr.employees WHERE employee_no = 'SMP-E-027';
  IF NOT EXISTS (SELECT 1 FROM hr.acrs a
                  WHERE a.employee_id = v_emp.id AND a.acr_year = 2026 AND a.status <> 'cancelled') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                         rater_employee_id, countersigner_employee_id, due_date)
    VALUES (v_emp.id, 2026, '2026-01-01', '2026-12-31', v_t_off, v_emp.current_office_id,
            v_e017, v_e011, '2027-01-31')
    RETURNING id INTO v_acr;
    PERFORM set_config('app.user_id', u_e027::text, true);
    UPDATE hr.acrs SET status = 'self_submitted' WHERE id = v_acr;
    PERFORM set_config('app.user_id', u_rater::text, true);
    INSERT INTO hr.acr_item_scores (acr_id, item_id, entered_by, marks_x100)
    SELECT v_acr, i.id, 'rater', 340 FROM hr.acr_form_items i WHERE i.template_id = v_t_off;
    UPDATE hr.acrs SET status = 'rated' WHERE id = v_acr;
  END IF;

  -- SMP-E-025: 2026, requested and overdue --------------------------------------------
  SELECT * INTO v_emp FROM hr.employees WHERE employee_no = 'SMP-E-025';
  IF NOT EXISTS (SELECT 1 FROM hr.acrs a
                  WHERE a.employee_id = v_emp.id AND a.acr_year = 2026 AND a.status <> 'cancelled') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.acrs (employee_id, acr_year, period_from, period_to, template_id, office_id,
                         rater_employee_id, countersigner_employee_id, due_date)
    VALUES (v_emp.id, 2026, '2026-01-01', '2026-12-31', v_t_staff, v_emp.current_office_id,
            v_e017, v_e011, '2026-03-31');
  END IF;
END
$$;

COMMIT;
