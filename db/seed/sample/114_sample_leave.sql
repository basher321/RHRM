-- 114_sample_leave.sql
-- SAMPLE leave data for development only.
--   * Opening balances on 2026-01-01 for every sample employee with a posting:
--     earned_full 60.00, half_average 30.00, casual 20.00 days.
--   * Applications, drafted by sample_hr_maker (hrd_officer) and decided by
--     sample_hr_checker (super_admin), one in each status:
--       SMP-E-001 earned  2026-12-07..09  submitted
--       SMP-E-002 casual  2026-12-14..15  recommended
--       SMP-E-003 earned  2026-11-03..05  approved   (past: attendance reprocessed)
--       SMP-E-004 casual  2026-11-30..12-01 rejected
--       SMP-E-005 earned  2026-12-21..22  withdrawn
--       SMP-E-006 earned  2026-12-28..30  approved, then cancelled
--       SMP-E-007 earned  2026-11-01..10  approved, then curtailed (rejoined 2026-11-04)
--   * One approved encashment for SMP-E-009 (on PRL) on 2026-11-01.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105, 107, 108, 112, 113 and
-- the seed db/seed/014_leave.sql.
-- Safe to run more than once: an opening balance, an application (by its reason text)
-- or an encashment that already exists is skipped.

BEGIN;

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_emp     uuid;
  v_type    uuid;
  v_id      uuid;
  r         record;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL
     OR NOT EXISTS (SELECT 1 FROM hr.leave_types WHERE leave_code = 'casual' AND has_balance) THEN
    RAISE EXCEPTION '114_sample_leave: sample users or the leave seed are missing (run the seeds, 105 and 107 first)';
  END IF;

  -- Opening balances (approve on leave: the checker) --------------------------------
  PERFORM set_config('app.user_id', v_checker::text, true);
  INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100, remarks)
  SELECT e.id, t.id, DATE '2026-01-01', 'opening', 'credit', v.days_x100, 'SAMPLE opening balance'
    FROM hr.employees e
    JOIN (VALUES ('earned_full', 6000), ('half_average', 3000), ('casual', 2000)) AS v (leave_code, days_x100)
      ON true
    JOIN hr.leave_types t ON t.leave_code = v.leave_code
   WHERE e.is_sample AND e.employee_no LIKE 'SMP-E-%'
     AND EXISTS (SELECT 1 FROM hr.employee_postings p WHERE p.employee_id = e.id)
     AND NOT EXISTS (SELECT 1 FROM hr.leave_ledger l
                      WHERE l.employee_id = e.id AND l.leave_type_id = t.id AND l.entry_kind = 'opening');

  -- Applications --------------------------------------------------------------------
  FOR r IN
    SELECT * FROM (VALUES
      ('SMP-E-001', 'earned_full', DATE '2026-12-07', DATE '2026-12-09', 'submitted',   NULL::date),
      ('SMP-E-002', 'casual',      DATE '2026-12-14', DATE '2026-12-15', 'recommended', NULL),
      ('SMP-E-003', 'earned_full', DATE '2026-11-03', DATE '2026-11-05', 'approved',    NULL),
      ('SMP-E-004', 'casual',      DATE '2026-11-30', DATE '2026-12-01', 'rejected',    NULL),
      ('SMP-E-005', 'earned_full', DATE '2026-12-21', DATE '2026-12-22', 'withdrawn',   NULL),
      ('SMP-E-006', 'earned_full', DATE '2026-12-28', DATE '2026-12-30', 'cancelled',   NULL),
      ('SMP-E-007', 'earned_full', DATE '2026-11-01', DATE '2026-11-10', 'curtailed',   DATE '2026-11-04')
    ) AS t (employee_no, leave_code, from_date, to_date, final_status, rejoined_on)
  LOOP
    SELECT id INTO v_emp  FROM hr.employees   WHERE employee_no = r.employee_no;
    SELECT id INTO v_type FROM hr.leave_types WHERE leave_code  = r.leave_code;
    CONTINUE WHEN v_emp IS NULL;
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.leave_applications a
                           WHERE a.employee_id = v_emp AND a.reason = 'SAMPLE ' || r.final_status);

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason, leave_address)
    VALUES (v_emp, v_type, r.from_date, r.to_date, 'SAMPLE ' || r.final_status, 'Home address (sample)')
    RETURNING id INTO v_id;
    CONTINUE WHEN r.final_status = 'submitted';

    IF r.final_status = 'withdrawn' THEN
      UPDATE hr.leave_applications SET status = 'withdrawn' WHERE id = v_id;   -- the submitter
      CONTINUE;
    END IF;

    PERFORM set_config('app.user_id', v_checker::text, true);
    IF r.final_status = 'recommended' THEN
      UPDATE hr.leave_applications SET status = 'recommended' WHERE id = v_id;
    ELSIF r.final_status = 'rejected' THEN
      UPDATE hr.leave_applications SET status = 'rejected', decision_note = 'SAMPLE not now' WHERE id = v_id;
    ELSE
      UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_id;
      IF r.final_status = 'cancelled' THEN
        UPDATE hr.leave_applications SET status = 'cancelled', decision_note = 'SAMPLE plans changed' WHERE id = v_id;
      ELSIF r.final_status = 'curtailed' THEN
        UPDATE hr.leave_applications SET status = 'curtailed', rejoined_on = r.rejoined_on WHERE id = v_id;
      END IF;
    END IF;
  END LOOP;

  -- Encashment ----------------------------------------------------------------------
  SELECT id INTO v_emp FROM hr.employees WHERE employee_no = 'SMP-E-009';
  IF v_emp IS NOT NULL AND NOT EXISTS (SELECT 1 FROM hr.leave_encashments x WHERE x.employee_id = v_emp) THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    v_id := hr.propose_leave_encashment(v_emp, DATE '2026-11-01');
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.leave_encashments SET status = 'approved' WHERE id = v_id;
  END IF;
END
$$;

COMMIT;
