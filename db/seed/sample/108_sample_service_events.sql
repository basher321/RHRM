-- 108_sample_service_events.sql
-- SAMPLE service events for the sample employees of 105_sample_employees.sql.
-- Development data only.
--
-- Maker sample_hr_maker (hrd_officer, from 107) creates; checker sample_hr_checker
-- issues. Issuing disciplinary orders and separations needs approve on
-- disciplinary_cases / service_events, which only super_admin has, so this file gives
-- the DISABLED sample checker (no password, cannot sign in) the super_admin role. The
-- real hrd_officer role is not changed.
--
--   SMP-E-001: 2 legacy entries from the paper book (before the first posting).
--   SMP-E-037: charge sheet SMP-CS-001 (complaint) -> reply received -> decided
--              'punished', with issued censure SMP-PU-001.
--   SMP-E-038: charge sheet SMP-CS-002 under inquiry (inquiry officer SMP-E-039) and
--              issued suspension SMP-SU-001 linked to it.
--   SMP-E-040: issued resignation SMP-SE-001.
--   SMP-E-034: draft charge sheet SMP-CS-003 (never shown in the service book).
-- Order numbers are fixed, so the real office_order_no sequence is not used.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 107_sample_orders.sql.
-- Safe to run more than once: an order whose order_no exists, or a legacy entry with
-- the same employee, date and particulars, is skipped.

BEGIN;

INSERT INTO hr.user_roles (user_id, role_id, scope_kind, valid_from)
SELECT u.id, r.id, 'all_offices', '2000-01-01'
  FROM hr.app_users u CROSS JOIN hr.roles r
 WHERE u.username = 'sample_hr_checker'
   AND r.role_code = 'super_admin'
   AND NOT EXISTS (SELECT 1 FROM hr.user_roles ur
                    WHERE ur.user_id = u.id AND ur.role_id = r.id AND ur.scope_kind = 'all_offices');

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_e001    uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-001');
  v_e034    uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-034');
  v_e037    uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-037');
  v_e038    uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-038');
  v_e039    uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-039');
  v_e040    uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-040');
  v_cs1     uuid;
  v_cs2     uuid;
  v_id      uuid;
  r         record;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL OR v_e040 IS NULL THEN
    RAISE EXCEPTION '108_sample_service_events: sample users or employees are missing (run 105 and 107 first)';
  END IF;

  -- Legacy entries (paper period, before the first posting) -------------------------
  PERFORM set_config('app.user_id', v_maker::text, true);
  FOR r IN
    SELECT * FROM (VALUES
      (date '1996-01-15', 'Sample legacy entry: apprenticeship at a sample branch', 'SAMPLE p.1'),
      (date '1997-07-01', 'Sample legacy entry: training at a sample institute',    'SAMPLE p.2')
    ) AS l (event_date, particulars, source_page)
  LOOP
    IF NOT EXISTS (SELECT 1 FROM hr.service_book_legacy
                    WHERE employee_id = v_e001 AND event_date = r.event_date
                      AND particulars = r.particulars) THEN
      INSERT INTO hr.service_book_legacy (employee_id, event_date, particulars, source_page)
      VALUES (v_e001, r.event_date, r.particulars, r.source_page);
    END IF;
  END LOOP;

  -- SMP-E-037: charge sheet decided 'punished' with an issued censure ---------------
  IF NOT EXISTS (SELECT 1 FROM hr.charge_sheets WHERE order_no = 'SMP-CS-001') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.charge_sheets (order_no, order_date, employee_id, allegations, source, reply_due_date, comments)
    VALUES ('SMP-CS-001', '2026-02-01', v_e037, 'Sample allegation: cash shortage (fictitious)',
            'complaint', '2026-02-20', 'SAMPLE')
    RETURNING id INTO v_cs1;

    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.charge_sheets SET status = 'issued' WHERE id = v_cs1;
    UPDATE hr.charge_sheets SET status = 'reply_received', reply_received_on = '2026-02-18' WHERE id = v_cs1;

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.punishments (order_no, order_date, employee_id, charge_sheet_id, punishment_kind,
                                effective_from, details, comments)
    VALUES ('SMP-PU-001', '2026-04-01', v_e037, v_cs1, 'censure', '2026-04-01',
            'Sample censure', 'SAMPLE')
    RETURNING id INTO v_id;

    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.punishments SET status = 'issued' WHERE id = v_id;
    UPDATE hr.charge_sheets
       SET status = 'decided', decision = 'punished', decision_on = '2026-04-01',
           decision_order_no = 'SMP-DEC-001'
     WHERE id = v_cs1;
  END IF;

  -- SMP-E-038: charge sheet under inquiry and an issued suspension ------------------
  IF NOT EXISTS (SELECT 1 FROM hr.charge_sheets WHERE order_no = 'SMP-CS-002') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.charge_sheets (order_no, order_date, employee_id, allegations, source,
                                  inquiry_officer_id, comments)
    VALUES ('SMP-CS-002', '2026-04-20', v_e038, 'Sample allegation: irregular loan sanction (fictitious)',
            'audit_part1', v_e039, 'SAMPLE')
    RETURNING id INTO v_cs2;

    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.charge_sheets SET status = 'issued' WHERE id = v_cs2;
    UPDATE hr.charge_sheets SET status = 'under_inquiry' WHERE id = v_cs2;
  ELSE
    SELECT id INTO v_cs2 FROM hr.charge_sheets WHERE order_no = 'SMP-CS-002';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM hr.suspensions WHERE order_no = 'SMP-SU-001') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.suspensions (order_no, order_date, employee_id, charge_sheet_id, reason,
                                effective_from, comments)
    VALUES ('SMP-SU-001', '2026-05-01', v_e038, v_cs2, 'Sample: pending inquiry',
            '2026-05-01', 'SAMPLE')
    RETURNING id INTO v_id;

    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.suspensions SET status = 'issued' WHERE id = v_id;
  END IF;

  -- SMP-E-040: issued resignation ---------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.separations WHERE order_no = 'SMP-SE-001') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.separations (order_no, order_date, employee_id, separation_kind, effective_date,
                                reason, comments)
    VALUES ('SMP-SE-001', '2026-08-15', v_e040, 'resigned', '2026-09-01',
            'Sample: resigned for personal reasons', 'SAMPLE')
    RETURNING id INTO v_id;

    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.separations SET status = 'issued' WHERE id = v_id;
  END IF;

  -- SMP-E-034: draft charge sheet ---------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.charge_sheets WHERE order_no = 'SMP-CS-003') THEN
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.charge_sheets (order_no, order_date, employee_id, allegations, source, comments)
    VALUES ('SMP-CS-003', '2026-11-01', v_e034, 'Sample allegation: draft only (fictitious)',
            'other', 'SAMPLE');
  END IF;
END
$$;

COMMIT;
