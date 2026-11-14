-- 109_sample_planning.sql
-- SAMPLE planning data for specs/09 (migration 010). Development data only.
--   Sanctioned posts for the 15 sample offices (effective 2000-01-01):
--     each branch: manager 1, second_officer 1, cashier 1, field_officer 1;
--     each zone: zm 1, field_officer 2; each division: divisional_gm 1, desk_officer 2;
--     Head Office: head_of_department 2, desk_officer 2.
--   Requests (submitted by sample_hr_maker from 107):
--     SMP-E-019 transfer request to Godagari Branch (Sample);
--     SMP-E-024 stay request on its issued transfer order SMP-TR-002.
--   Promotion cycle 2026-12-spo (PO -> SPO, eligibility 2026-12-01, minimum 3 years,
--   2 vacancies), opened and with candidates built.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 107 and 108. Safe to run
-- more than once: a sanctioned row with the same office, post and start date, an open
-- request for the same employee, or an existing cycle code is skipped.

BEGIN;

-- Sanctioned posts --------------------------------------------------------------------
INSERT INTO hr.sanctioned_posts (office_id, post_id, sanctioned_count, effective_from)
SELECT o.id, po.id, v.cnt, '2000-01-01'
  FROM hr.offices o
  JOIN (VALUES
          ('branch',      'manager',            1),
          ('branch',      'second_officer',     1),
          ('branch',      'cashier',            1),
          ('branch',      'field_officer',      1),
          ('zone',        'zm',                 1),
          ('zone',        'field_officer',      2),
          ('division',    'divisional_gm',      1),
          ('division',    'desk_officer',       2),
          ('head_office', 'head_of_department', 2),
          ('head_office', 'desk_officer',       2)
       ) AS v (office_level, post_code, cnt) ON v.office_level = o.office_level
  JOIN hr.posts po ON po.post_code = v.post_code
 WHERE o.is_sample
   AND NOT EXISTS (SELECT 1 FROM hr.sanctioned_posts sp
                    WHERE sp.office_id = o.id AND sp.post_id = po.id
                      AND sp.designation_id IS NULL AND sp.effective_from = '2000-01-01');

DO $$
DECLARE
  v_maker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_e019  uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-019');
  v_e024  uuid := (SELECT id FROM hr.employees WHERE employee_no = 'SMP-E-024');
  v_tr2   uuid := (SELECT id FROM hr.transfer_orders WHERE order_no = 'SMP-TR-002');
  v_cycle uuid;
BEGIN
  IF v_maker IS NULL OR v_e019 IS NULL OR v_tr2 IS NULL THEN
    RAISE EXCEPTION '109_sample_planning: sample users, employees or orders are missing (run 105 and 107 first)';
  END IF;
  PERFORM set_config('app.user_id', v_maker::text, true);

  -- Requests ------------------------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.transfer_requests
                  WHERE employee_id = v_e019 AND status IN ('submitted', 'forwarded')) THEN
    INSERT INTO hr.transfer_requests (employee_id, request_kind, desired_office_id, reason)
    VALUES (v_e019, 'transfer', (SELECT id FROM hr.offices WHERE office_code = 'SMP-BR-03'),
            'Sample: closer to family');
  END IF;

  IF NOT EXISTS (SELECT 1 FROM hr.transfer_requests
                  WHERE employee_id = v_e024 AND status IN ('submitted', 'forwarded')) THEN
    INSERT INTO hr.transfer_requests (employee_id, request_kind, transfer_order_id, reason)
    VALUES (v_e024, 'stay', v_tr2, 'Sample: child''s board examinations');
  END IF;

  -- December promotion cycle ------------------------------------------------------
  IF NOT EXISTS (SELECT 1 FROM hr.promotion_cycles WHERE cycle_code = '2026-12-spo') THEN
    INSERT INTO hr.promotion_cycles
      (cycle_code, cycle_year, cycle_month, from_designation_id, to_designation_id,
       eligibility_date, min_years_in_designation, vacancies_count)
    VALUES
      ('2026-12-spo', 2026, 12,
       (SELECT id FROM hr.designations WHERE desig_code = 'po'),
       (SELECT id FROM hr.designations WHERE desig_code = 'spo'),
       '2026-12-01', 3, 2)
    RETURNING id INTO v_cycle;
    UPDATE hr.promotion_cycles SET status = 'open' WHERE id = v_cycle;
    PERFORM hr.build_promotion_candidates(v_cycle);
  END IF;
END
$$;

COMMIT;
