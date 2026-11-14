-- 107_sample_orders.sql
-- SAMPLE appointments, transfer and promotion orders and charge handovers for the
-- sample employees of 105_sample_employees.sql, in different statuses. Development data
-- only.
--
-- Two DISABLED sample users (no password, cannot sign in) act as maker and checker so
-- the orders go through the normal maker-checker triggers: sample_hr_maker creates,
-- sample_hr_checker issues. Both hold hrd_officer for all offices (approve on transfers
-- and promotions, not on service_events, so appointments stay draft or cancelled).
--
-- Order numbers are fixed (SMP-AP-*, SMP-TR-*, SMP-PR-*) so the real office_order_no
-- sequence is not used.
--   Appointments: SMP-AP-001 draft, SMP-AP-002 cancelled.
--   Transfers:    SMP-TR-001 draft, 002 issued, 003 released, 004 joined, 005 stayed,
--                 006 cancelled.
--   Promotions:   SMP-PR-001 joined (same office), SMP-PR-002 issued (another office).
--   Handovers:    one completed (linked to SMP-TR-004), one draft.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105_sample_employees.sql.
-- Safe to run more than once: an order whose order_no exists, or a handover with the
-- same office, people and date, is skipped.

BEGIN;

-- Sample maker and checker (disabled, no password).
INSERT INTO hr.app_users (username, display_name, status, must_change_password)
VALUES ('sample_hr_maker',   'Sample HR Maker',   'disabled', true),
       ('sample_hr_checker', 'Sample HR Checker', 'disabled', true)
ON CONFLICT (username) DO NOTHING;

INSERT INTO hr.user_roles (user_id, role_id, scope_kind, valid_from)
SELECT u.id, r.id, 'all_offices', '2000-01-01'
  FROM hr.app_users u CROSS JOIN hr.roles r
 WHERE u.username IN ('sample_hr_maker', 'sample_hr_checker')
   AND r.role_code = 'hrd_officer'
   AND NOT EXISTS (SELECT 1 FROM hr.user_roles ur
                    WHERE ur.user_id = u.id AND ur.role_id = r.id AND ur.scope_kind = 'all_offices');

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_so_post uuid := (SELECT id FROM hr.posts WHERE post_code = 'second_officer');
  v_mgr     uuid := (SELECT id FROM hr.posts WHERE post_code = 'manager');
  v_spo     uuid := (SELECT id FROM hr.designations WHERE desig_code = 'spo');
  v_id      uuid;
  v_tr4     uuid;
  r         record;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM hr.employees WHERE employee_no = 'SMP-E-040') THEN
    RAISE EXCEPTION '107_sample_orders: sample employees are missing (run 105_sample_employees.sql first)';
  END IF;

  -- Appointments ----------------------------------------------------------------------
  FOR r IN
    SELECT * FROM (VALUES
      ('SMP-AP-001', 'Sample Candidate 01', 'draft'),
      ('SMP-AP-002', 'Sample Candidate 02', 'cancelled')
    ) AS a (order_no, candidate, final_status)
  LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.appointments WHERE order_no = r.order_no);
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.appointments
      (order_no, order_date, candidate_name_en, father_name_en, address_text, office_id,
       designation_id, post_id, class_id, join_by_date, comments)
    VALUES
      (r.order_no, '2026-11-01', r.candidate, 'Sample Father of ' || r.candidate,
       'Sample address', (SELECT id FROM hr.offices WHERE office_code = 'SMP-BR-02'),
       (SELECT id FROM hr.designations WHERE desig_code = 'officer'),
       (SELECT id FROM hr.posts WHERE post_code = 'field_officer'),
       (SELECT id FROM hr.employee_classes WHERE class_code = 'permanent'),
       '2026-12-31', 'SAMPLE')
    RETURNING id INTO v_id;
    IF r.final_status = 'cancelled' THEN
      UPDATE hr.appointments SET status = 'cancelled', cancel_reason = 'Sample: cancelled before issue'
       WHERE id = v_id;
    END IF;
  END LOOP;

  -- Transfer orders -------------------------------------------------------------------
  FOR r IN
    SELECT * FROM (VALUES
      ('SMP-TR-001', 'SMP-E-018', 'SMP-BR-02', date '2026-10-01', 'draft',     NULL::date,      NULL::date),
      ('SMP-TR-002', 'SMP-E-024', 'SMP-BR-04', date '2026-09-01', 'issued',    NULL,            NULL),
      ('SMP-TR-003', 'SMP-E-027', 'SMP-BR-03', date '2026-08-01', 'released',  date '2026-08-20', NULL),
      ('SMP-TR-004', 'SMP-E-030', 'SMP-BR-06', date '2026-02-15', 'joined',    date '2026-03-01', date '2026-03-15'),
      ('SMP-TR-005', 'SMP-E-036', 'SMP-BR-08', date '2026-07-01', 'stayed',    NULL,            NULL),
      ('SMP-TR-006', 'SMP-E-039', 'SMP-BR-07', date '2026-06-01', 'cancelled', NULL,            NULL)
    ) AS t (order_no, employee_no, to_office, order_date, final_status, release_date, joined_on)
  LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.transfer_orders WHERE order_no = r.order_no);

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.transfer_orders
      (order_no, order_date, employee_id, to_office_id, to_post_id, reason, comments)
    VALUES
      (r.order_no, r.order_date,
       (SELECT id FROM hr.employees WHERE employee_no = r.employee_no),
       (SELECT id FROM hr.offices WHERE office_code = r.to_office),
       v_so_post, 'Sample transfer', 'SAMPLE')
    RETURNING id INTO v_id;

    IF r.final_status = 'cancelled' THEN
      UPDATE hr.transfer_orders SET status = 'cancelled', cancel_reason = 'Sample: cancelled before issue'
       WHERE id = v_id;
      CONTINUE;
    END IF;
    CONTINUE WHEN r.final_status = 'draft';

    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.transfer_orders SET status = 'issued' WHERE id = v_id;
    IF r.final_status = 'stayed' THEN
      UPDATE hr.transfer_orders SET status = 'stayed', comments = 'SAMPLE: transfer stayed'
       WHERE id = v_id;
      CONTINUE;
    END IF;
    CONTINUE WHEN r.final_status = 'issued';

    UPDATE hr.transfer_orders SET status = 'released', release_date = r.release_date WHERE id = v_id;
    CONTINUE WHEN r.final_status = 'released';

    UPDATE hr.transfer_orders SET status = 'joined', joined_on = r.joined_on WHERE id = v_id;
  END LOOP;

  -- Promotion orders ------------------------------------------------------------------
  FOR r IN
    SELECT * FROM (VALUES
      ('SMP-PR-001', 'SMP-E-023', 'SMP-BR-03', date '2026-01-01', 'joined', date '2026-01-15'),
      ('SMP-PR-002', 'SMP-E-026', 'SMP-BR-05', date '2026-10-15', 'issued', NULL::date)
    ) AS p (order_no, employee_no, to_office, order_date, final_status, joined_on)
  LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.promotion_orders WHERE order_no = r.order_no);

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.promotion_orders
      (order_no, order_date, employee_id, to_designation_id, to_post_id, to_office_id,
       promotion_effective_date, comments)
    VALUES
      (r.order_no, r.order_date,
       (SELECT id FROM hr.employees WHERE employee_no = r.employee_no),
       v_spo, v_mgr, (SELECT id FROM hr.offices WHERE office_code = r.to_office),
       r.order_date, 'SAMPLE')
    RETURNING id INTO v_id;

    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.promotion_orders SET status = 'issued' WHERE id = v_id;
    CONTINUE WHEN r.final_status = 'issued';

    -- Same office: joins directly without a release.
    UPDATE hr.promotion_orders SET status = 'joined', joined_on = r.joined_on WHERE id = v_id;
  END LOOP;

  -- Charge handovers ------------------------------------------------------------------
  PERFORM set_config('app.user_id', v_maker::text, true);
  SELECT id INTO v_tr4 FROM hr.transfer_orders WHERE order_no = 'SMP-TR-004';

  IF NOT EXISTS (SELECT 1 FROM hr.charge_handovers h
                  WHERE h.office_id = (SELECT id FROM hr.offices WHERE office_code = 'SMP-BR-05')
                    AND h.handed_over_by = (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-030')
                    AND h.taken_over_by  = (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-029')
                    AND h.handover_date  = '2026-03-14') THEN
    INSERT INTO hr.charge_handovers
      (office_id, post_id, handed_over_by, taken_over_by, handover_date, transfer_order_id, remarks)
    VALUES
      ((SELECT id FROM hr.offices WHERE office_code = 'SMP-BR-05'), v_so_post,
       (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-030'),
       (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-029'),
       '2026-03-14', v_tr4, 'SAMPLE: handover before transfer')
    RETURNING id INTO v_id;
    UPDATE hr.charge_handovers SET status = 'completed' WHERE id = v_id;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM hr.charge_handovers h
                  WHERE h.office_id = (SELECT id FROM hr.offices WHERE office_code = 'SMP-BR-01')
                    AND h.handed_over_by = (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-017')
                    AND h.taken_over_by  = (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-018')
                    AND h.handover_date  = '2026-11-01') THEN
    INSERT INTO hr.charge_handovers
      (office_id, post_id, handed_over_by, taken_over_by, handover_date, remarks)
    VALUES
      ((SELECT id FROM hr.offices WHERE office_code = 'SMP-BR-01'), v_mgr,
       (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-017'),
       (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-018'),
       '2026-11-01', 'SAMPLE: handover pending');
  END IF;
END
$$;

COMMIT;
