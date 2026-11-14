-- 113_sample_attendance.sql
-- SAMPLE attendance for development only.
--   * Devices: one biometric device per sample branch (SMP-BIO-01..08 for SMP-BR-01..08).
--   * Enrol IDs: biometric enrol ID 'SMP-NNN' for each sample employee SMP-E-NNN, valid
--     from 2026-10-26.
--   * Punches: two weeks, 2026-10-26 to 2026-11-08, Sunday to Thursday only; in between
--     08:55 and 09:25, out between 16:40 and 18:10 (Asia/Dhaka), varied by employee and
--     day. Branch staff punch on their branch device; others with no device code.
--     Imported through hr.import_punches by sample_hr_checker (super_admin).
--   * Processed days: hr.process_attendance for every date in the range.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105 and 107 and the seed
-- db/seed/013_attendance.sql.
-- Safe to run more than once: devices and enrol IDs are skipped when present, the
-- punches are imported only when no SAMPLE punch exists yet, and re-processing a day
-- writes nothing when nothing has changed.

BEGIN;

DO $$
DECLARE
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_rows    jsonb;
  v_d       date;
BEGIN
  IF v_checker IS NULL OR NOT EXISTS (SELECT 1 FROM hr.shifts WHERE shift_code = 'general') THEN
    RAISE EXCEPTION '113_sample_attendance: sample users or attendance seed missing (run the seeds, 105 and 107 first)';
  END IF;
  PERFORM set_config('app.user_id', v_checker::text, true);

  -- Devices -------------------------------------------------------------------------
  INSERT INTO hr.attendance_devices (device_code, device_kind, office_id, serial_no)
  SELECT 'SMP-BIO-' || right(o.office_code, 2), 'biometric', o.id, 'SAMPLE-' || right(o.office_code, 2)
    FROM hr.offices o
   WHERE o.office_code LIKE 'SMP-BR-%' AND o.is_sample
     AND NOT EXISTS (SELECT 1 FROM hr.attendance_devices d
                      WHERE d.device_code = 'SMP-BIO-' || right(o.office_code, 2));

  -- Enrol IDs -----------------------------------------------------------------------
  INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)
  SELECT e.id, 'biometric', 'SMP-' || right(e.employee_no, 3), DATE '2026-10-26'
    FROM hr.employees e
   WHERE e.is_sample AND e.employee_no LIKE 'SMP-E-%'
     AND NOT EXISTS (SELECT 1 FROM hr.employee_device_ids x
                      WHERE x.device_kind = 'biometric' AND x.enrol_id = 'SMP-' || right(e.employee_no, 3));

  -- Punches -------------------------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.attendance_punches p
                  WHERE p.device_kind = 'biometric' AND p.enrol_id LIKE 'SMP-%') THEN
    SELECT jsonb_agg(jsonb_build_object(
             'device_code', x.device_code,
             'device_kind', 'biometric',
             'enrol_id',    x.enrol_id,
             'punched_at',  to_char(x.punch_local, 'YYYY-MM-DD"T"HH24:MI:SS')))
      INTO v_rows
      FROM (
        SELECT ed.enrol_id,
               CASE WHEN o.office_code LIKE 'SMP-BR-%' THEN 'SMP-BIO-' || right(o.office_code, 2) END AS device_code,
               t.punch_local
          FROM hr.employee_device_ids ed
          JOIN hr.employees e ON e.id = ed.employee_id AND e.is_sample
          CROSS JOIN generate_series(DATE '2026-10-26', DATE '2026-11-08', interval '1 day') AS g (d)
          JOIN hr.employee_postings p
            ON p.employee_id = e.id
           AND p.effective_from <= g.d::date AND (p.effective_to IS NULL OR g.d::date < p.effective_to)
          JOIN hr.offices o ON o.id = p.office_id
          CROSS JOIN LATERAL (
            VALUES (g.d::date + time '08:55'
                    + make_interval(mins => (right(e.employee_no, 3)::int * 7 + extract(day FROM g.d)::int) % 31)),
                   (g.d::date + time '16:40'
                    + make_interval(mins => (right(e.employee_no, 3)::int * 11 + extract(day FROM g.d)::int) % 91))
          ) AS t (punch_local)
         WHERE ed.device_kind = 'biometric' AND ed.enrol_id LIKE 'SMP-%'
           AND extract(isodow FROM g.d) NOT IN (5, 6)            -- no punches on Friday and Saturday
      ) x;

    IF v_rows IS NOT NULL THEN
      PERFORM hr.import_punches('sample', '113_sample_attendance.sql', v_rows);
    END IF;
  END IF;

  -- Processed days ------------------------------------------------------------------
  FOR v_d IN SELECT g.d::date FROM generate_series(DATE '2026-10-26', DATE '2026-11-08', interval '1 day') AS g (d) LOOP
    PERFORM hr.process_attendance(v_d, NULL);
  END LOOP;
END
$$;

COMMIT;
