-- 116_sample_medical_rewards.sql
-- SAMPLE medical claims, achievements and rewards for development only.
-- sample_hr_maker submits and records; sample_hr_checker checks and issues; superadmin
-- approves (a claim needs three different users).
--   * Claims (fiscal year 2026, seed claim types and provisional rules):
--       SMP-E-010 outdoor treatment, self, Tk 4,500            - submitted
--       SMP-E-011 medicine, spouse, Tk 3,200                   - checked
--       SMP-E-012 hospitalisation, child, Tk 62,000            - approved (capped at Tk 50,000)
--       SMP-E-013 spectacles, self, Tk 6,000                   - paid (bank)
--       SMP-E-014 dental, parent, Tk 2,500                     - rejected
--   * Achievements:
--       SMP-E-015 reward 'Best loan recovery (Sample)', Tk 5,000  - issued
--       SMP-E-016 special achievement 'Branch automation (Sample)' - issued
--       SMP-E-017 reward 'Deposit drive (Sample)', Tk 2,000       - draft
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105, 107, 112 and the seed
-- db/seed/016_medical.sql.
-- Safe to run more than once: a claim is skipped when the employee already has a claim
-- of that type for that treatment date; an achievement when the employee already has
-- one with that subject.

BEGIN;

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_sa      uuid := (SELECT id FROM hr.app_users WHERE username = 'superadmin');
  v_emp     uuid;
  v_type    uuid;
  v_id      uuid;
  r         record;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL OR v_sa IS NULL THEN
    RAISE EXCEPTION '116_sample_medical_rewards: sample users or superadmin are missing (run the seeds and 105 first)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.medical_claim_types WHERE claim_type_code = 'hospitalisation') THEN
    RAISE EXCEPTION '116_sample_medical_rewards: the medical seed is missing (run db/seed/016_medical.sql first)';
  END IF;

  -- Claims ---------------------------------------------------------------------------
  FOR r IN
    SELECT * FROM (VALUES
      ('SMP-E-010', 'outdoor_treatment', 'self',   'Patient Self (Sample)',     DATE '2026-08-05', DATE '2026-08-05', NULL::text,                    450000::bigint,  'submitted'),
      ('SMP-E-011', 'medicine',          'spouse', 'Spouse of SMP-E-011',       DATE '2026-08-10', DATE '2026-08-20', NULL,                          320000,          'checked'),
      ('SMP-E-012', 'hospitalisation',   'child',  'Child of SMP-E-012',        DATE '2026-09-01', DATE '2026-09-04', 'Rajshahi Medical College Hospital', 6200000, 'approved'),
      ('SMP-E-013', 'spectacles',        'self',   'Patient Self (Sample)',     DATE '2026-09-15', DATE '2026-09-15', NULL,                          600000,          'paid'),
      ('SMP-E-014', 'dental',            'parent', 'Parent of SMP-E-014',       DATE '2026-10-02', DATE '2026-10-02', NULL,                          250000,          'rejected')
    ) AS x (employee_no, type_code, patient_kind, patient_name, t_from, t_to, hospital, claimed, target)
  LOOP
    SELECT id INTO v_emp FROM hr.employees WHERE employee_no = r.employee_no;
    SELECT id INTO v_type FROM hr.medical_claim_types WHERE claim_type_code = r.type_code;
    IF v_emp IS NULL THEN
      RAISE EXCEPTION '116_sample_medical_rewards: sample employee % is missing (run 105 first)', r.employee_no;
    END IF;
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.medical_claims c
                           WHERE c.employee_id = v_emp AND c.claim_type_id = v_type AND c.treatment_from = r.t_from);

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.medical_claims (employee_id, claim_type_id, patient_kind, patient_name,
                                   treatment_from, treatment_to, hospital_name, diagnosis_text,
                                   claimed_amount_poisha)
    VALUES (v_emp, v_type, r.patient_kind, r.patient_name, r.t_from, r.t_to, r.hospital,
            'SAMPLE claim', r.claimed)
    RETURNING id INTO v_id;

    IF r.target = 'rejected' THEN
      PERFORM set_config('app.user_id', v_checker::text, true);
      UPDATE hr.medical_claims SET status = 'rejected', reject_reason = 'SAMPLE: bills not attached'
       WHERE id = v_id;
    ELSIF r.target <> 'submitted' THEN
      PERFORM set_config('app.user_id', v_checker::text, true);
      UPDATE hr.medical_claims SET status = 'checked' WHERE id = v_id;
      IF r.target IN ('approved', 'paid') THEN
        PERFORM set_config('app.user_id', v_sa::text, true);
        UPDATE hr.medical_claims SET status = 'approved' WHERE id = v_id;
      END IF;
      IF r.target = 'paid' THEN
        UPDATE hr.medical_claims SET status = 'paid', paid_on = DATE '2026-10-10', paid_via = 'bank',
                                     payment_ref = 'SMP-MED-PAY-1'
         WHERE id = v_id;
      END IF;
    END IF;
  END LOOP;

  -- Achievements and rewards ---------------------------------------------------------
  FOR r IN
    SELECT * FROM (VALUES
      ('SMP-E-015', 'reward',              'Best loan recovery (Sample)',  DATE '2026-06-15', 500000::bigint, 'issued'),
      ('SMP-E-016', 'special_achievement', 'Branch automation (Sample)',   DATE '2026-06-20', NULL,           'issued'),
      ('SMP-E-017', 'reward',              'Deposit drive (Sample)',       DATE '2026-09-30', 200000,         'draft')
    ) AS x (employee_no, kind, subject, a_date, amount, target)
  LOOP
    SELECT id INTO v_emp FROM hr.employees WHERE employee_no = r.employee_no;
    IF v_emp IS NULL THEN
      RAISE EXCEPTION '116_sample_medical_rewards: sample employee % is missing (run 105 first)', r.employee_no;
    END IF;
    CONTINUE WHEN EXISTS (SELECT 1 FROM hr.achievements a WHERE a.employee_id = v_emp AND a.subject = r.subject);

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.achievements (employee_id, achievement_kind, subject, details, achievement_date,
                                 reward_amount_poisha, order_no, order_date)
    VALUES (v_emp, r.kind, r.subject, 'SAMPLE', r.a_date, r.amount,
            'SMP-REW-' || right(r.employee_no, 3), r.a_date)
    RETURNING id INTO v_id;
    IF r.target = 'issued' THEN
      PERFORM set_config('app.user_id', v_checker::text, true);
      UPDATE hr.achievements SET status = 'issued' WHERE id = v_id;
    END IF;
  END LOOP;
END
$$;

COMMIT;
