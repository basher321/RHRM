-- 115_sample_training.sql
-- SAMPLE training data for development only. sample_hr_maker (hrd_officer: create and
-- edit on training) makes; sample_hr_checker (super_admin: approve) approves.
--   * Courses SMP-TRN-01..04 at the RAKUB Training Institute.
--   * Calendar 2026-27 (fiscal_year 2026) with one item per course (2 batches x 25),
--     approved by the checker.
--   * Batches:
--       SMP-TRN-B1 (course 01, 2026-08-02..06) completed: SMP-E-010..012 completed with
--         certificates, instructor feedback for SMP-E-010;
--       SMP-TRN-B2 (course 02, 2026-12-06..10) ordered: SMP-E-013 released,
--         SMP-E-014 confirmed, SMP-E-016 rejected, SMP-E-017 withdrawn;
--       SMP-TRN-B3 (course 04, 2027-02-07..11) nominations_open: SMP-E-018 nominated.
--   * One external training for SMP-E-010.
-- No trainee feedback: sample employees have no user accounts.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105, 107, 113 and the seed
-- db/seed/015_training.sql.
-- Safe to run more than once: courses, the calendar, each batch (by code) and the
-- external training are skipped when they exist.

BEGIN;

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_rti     uuid := (SELECT id FROM hr.training_institutes WHERE institute_code = 'rti');
  v_cal     uuid;
  v_batch   uuid;
  v_nom     uuid;
  v_emp     uuid;
  r         record;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL OR v_rti IS NULL THEN
    RAISE EXCEPTION '115_sample_training: sample users or the training seed are missing (run the seeds, 105 and 107 first)';
  END IF;

  -- Courses --------------------------------------------------------------------------
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.training_courses (course_code, title_en, category, trainee_level, duration_value, duration_unit,
                                   default_institute_id, is_workshop, sort_order)
  VALUES
    ('SMP-TRN-01', 'Credit Management (Sample)',            'Credit',     'officer', 5, 'days', v_rti, false, 10),
    ('SMP-TRN-02', 'Agricultural Loan Appraisal (Sample)',  'Credit',     'officer', 5, 'days', v_rti, false, 20),
    ('SMP-TRN-03', 'ICT Security Workshop (Sample)',        'ICT',        'all',     1, 'days', v_rti, true,  30),
    ('SMP-TRN-04', 'Anti-Money Laundering (Sample)',        'Compliance', 'all',     5, 'days', v_rti, false, 40)
  ON CONFLICT (course_code) DO NOTHING;

  -- Calendar 2026-27 -----------------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.training_calendars WHERE fiscal_year = 2026) THEN
    INSERT INTO hr.training_calendars (fiscal_year, remarks) VALUES (2026, 'SAMPLE calendar 2026-27')
    RETURNING id INTO v_cal;
    INSERT INTO hr.training_calendar_items (calendar_id, course_id, planned_batches, trainees_per_batch, planned_quarter)
    SELECT v_cal, c.id, 2, 25, 1 + (c.sort_order / 10 - 1) % 4
      FROM hr.training_courses c WHERE c.course_code LIKE 'SMP-TRN-%';
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.training_calendars SET status = 'approved' WHERE id = v_cal;
  END IF;

  -- Batch B1: completed --------------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.training_batches WHERE batch_code = 'SMP-TRN-B1') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.training_batches (batch_code, course_id, calendar_item_id, institute_id, venue, delivery,
                                     start_date, end_date, capacity)
    SELECT 'SMP-TRN-B1', c.id,
           (SELECT i.id FROM hr.training_calendar_items i JOIN hr.training_calendars k ON k.id = i.calendar_id
             WHERE i.course_id = c.id AND k.fiscal_year = 2026),
           v_rti, 'RTI Rajshahi (sample)', 'in_house', DATE '2026-08-02', DATE '2026-08-06', 25
      FROM hr.training_courses c WHERE c.course_code = 'SMP-TRN-01'
    RETURNING id INTO v_batch;
    UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_batch;

    FOR r IN SELECT e.id FROM hr.employees e WHERE e.employee_no IN ('SMP-E-010', 'SMP-E-011', 'SMP-E-012')
              ORDER BY e.employee_no LOOP
      PERFORM set_config('app.user_id', v_maker::text, true);
      INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_batch, r.id);
    END LOOP;
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.training_nominations SET status = 'confirmed' WHERE batch_id = v_batch;
    UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_batch;
    PERFORM set_config('app.user_id', v_maker::text, true);
    UPDATE hr.training_nominations SET status = 'released', release_date = DATE '2026-07-28' WHERE batch_id = v_batch;
    UPDATE hr.training_batches SET status = 'running' WHERE id = v_batch;
    UPDATE hr.training_nominations SET status = 'attended' WHERE batch_id = v_batch;
    UPDATE hr.training_nominations SET status = 'completed', completed_on = DATE '2026-08-06', result_text = 'Passed'
     WHERE batch_id = v_batch;
    UPDATE hr.training_batches SET status = 'completed' WHERE id = v_batch;

    SELECT n.id INTO v_nom FROM hr.training_nominations n JOIN hr.employees e ON e.id = n.employee_id
     WHERE n.batch_id = v_batch AND e.employee_no = 'SMP-E-010';
    INSERT INTO hr.training_feedback (nomination_id, feedback_kind, rating_x100, comments)
    VALUES (v_nom, 'instructor', 450, 'SAMPLE active participant');
  END IF;

  -- Batch B2: ordered ----------------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.training_batches WHERE batch_code = 'SMP-TRN-B2') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.training_batches (batch_code, course_id, calendar_item_id, institute_id, venue, delivery,
                                     start_date, end_date, capacity)
    SELECT 'SMP-TRN-B2', c.id,
           (SELECT i.id FROM hr.training_calendar_items i JOIN hr.training_calendars k ON k.id = i.calendar_id
             WHERE i.course_id = c.id AND k.fiscal_year = 2026),
           v_rti, 'RTI Rajshahi (sample)', 'in_house', DATE '2026-12-06', DATE '2026-12-10', 25
      FROM hr.training_courses c WHERE c.course_code = 'SMP-TRN-02'
    RETURNING id INTO v_batch;
    UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_batch;

    FOR r IN SELECT e.id, e.employee_no FROM hr.employees e
              WHERE e.employee_no IN ('SMP-E-013', 'SMP-E-014', 'SMP-E-016', 'SMP-E-017')
              ORDER BY e.employee_no LOOP
      PERFORM set_config('app.user_id', v_maker::text, true);
      INSERT INTO hr.training_nominations (batch_id, employee_id) VALUES (v_batch, r.id) RETURNING id INTO v_nom;
      IF r.employee_no = 'SMP-E-017' THEN
        UPDATE hr.training_nominations SET status = 'withdrawn', remarks = 'SAMPLE not available' WHERE id = v_nom;
        CONTINUE;
      END IF;
      PERFORM set_config('app.user_id', v_checker::text, true);
      IF r.employee_no = 'SMP-E-016' THEN
        UPDATE hr.training_nominations SET status = 'rejected', remarks = 'SAMPLE not eligible' WHERE id = v_nom;
      ELSE
        UPDATE hr.training_nominations SET status = 'confirmed' WHERE id = v_nom;
      END IF;
    END LOOP;
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.training_batches SET status = 'ordered' WHERE id = v_batch;
    PERFORM set_config('app.user_id', v_maker::text, true);
    UPDATE hr.training_nominations n SET status = 'released', release_date = DATE '2026-12-01'
      FROM hr.employees e
     WHERE n.batch_id = v_batch AND e.id = n.employee_id AND e.employee_no = 'SMP-E-013';
  END IF;

  -- Batch B3: nominations open -------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.training_batches WHERE batch_code = 'SMP-TRN-B3') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.training_batches (batch_code, course_id, calendar_item_id, institute_id, venue, delivery,
                                     start_date, end_date, capacity)
    SELECT 'SMP-TRN-B3', c.id,
           (SELECT i.id FROM hr.training_calendar_items i JOIN hr.training_calendars k ON k.id = i.calendar_id
             WHERE i.course_id = c.id AND k.fiscal_year = 2026),
           v_rti, 'RTI Rajshahi (sample)', 'in_house', DATE '2027-02-07', DATE '2027-02-11', 25
      FROM hr.training_courses c WHERE c.course_code = 'SMP-TRN-04'
    RETURNING id INTO v_batch;
    UPDATE hr.training_batches SET status = 'nominations_open' WHERE id = v_batch;
    INSERT INTO hr.training_nominations (batch_id, employee_id)
    SELECT v_batch, e.id FROM hr.employees e WHERE e.employee_no = 'SMP-E-018';
  END IF;

  -- External training ----------------------------------------------------------------
  SELECT id INTO v_emp FROM hr.employees WHERE employee_no = 'SMP-E-010';
  IF v_emp IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.employee_external_trainings x
                                        WHERE x.employee_id = v_emp AND x.course_title = 'Foundation Course (Sample)') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.employee_external_trainings (employee_id, course_title, institute_text, from_date, to_date,
                                                duration_value, duration_unit, remarks)
    VALUES (v_emp, 'Foundation Course (Sample)', 'Sample Training Centre', DATE '2018-03-04', DATE '2018-04-26',
            8, 'weeks', 'SAMPLE');
  END IF;
END
$$;

COMMIT;
