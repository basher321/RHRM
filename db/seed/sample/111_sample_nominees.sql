-- 111_sample_nominees.sql
-- SAMPLE verified nominee declarations for sample employees. Development data only.
--
-- Each declaration goes through the normal workflow: sample_hr_maker (hrd_officer:
-- create and edit on nominees) drafts it, adds the nominees and submits;
-- sample_hr_checker (super_admin: approve) verifies. Effective from 2020-01-01, or from
-- the joining date if later.
--   SMP-E-001..030: pf, pension and gratuity.
--   SMP-E-031..034: pf only.
--   SMP-E-035..040: none (they appear in hr.v_missing_nominees).
-- Nominees: odd-numbered employees name their spouse (60%) and an adult son (40%);
-- even-numbered employees name their mother (100%). No ID numbers are stored: they
-- would need app.enc_key, which never appears in a file.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105, 107 and 108.
-- Safe to run more than once: an employee and scheme that already have a declaration
-- are skipped.

BEGIN;

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_emp     hr.employees%ROWTYPE;
  v_scheme  record;
  v_decl    uuid;
  v_from    date;
  i         int;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL
     OR NOT EXISTS (SELECT 1 FROM hr.nominee_schemes WHERE scheme_code = 'pf') THEN
    RAISE EXCEPTION '111_sample_nominees: sample users or nominee schemes are missing (run the seeds, 105, 107 and 108 first)';
  END IF;

  FOR i IN 1..34 LOOP
    SELECT * INTO v_emp FROM hr.employees WHERE employee_no = 'SMP-E-' || lpad(i::text, 3, '0');
    CONTINUE WHEN NOT FOUND;
    v_from := greatest(DATE '2020-01-01', v_emp.joining_date);

    FOR v_scheme IN
      SELECT s.id, s.scheme_code
        FROM hr.nominee_schemes s
       WHERE s.scheme_code IN ('pf', 'pension', 'gratuity')
         AND (i <= 30 OR s.scheme_code = 'pf')
       ORDER BY s.sort_order
    LOOP
      CONTINUE WHEN EXISTS (SELECT 1 FROM hr.nominee_declarations d
                             WHERE d.employee_id = v_emp.id AND d.scheme_id = v_scheme.id);

      PERFORM set_config('app.user_id', v_maker::text, true);
      INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from, remarks)
      VALUES (v_emp.id, v_scheme.id, v_from, v_from, 'Sample declaration')
      RETURNING id INTO v_decl;

      IF i % 2 = 1 THEN
        INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind, sort_order)
        VALUES (v_decl, 'Sample Spouse of ' || v_emp.employee_no,
                CASE WHEN v_emp.gender = 'female' THEN 'husband' ELSE 'wife' END,
                DATE '1985-01-01', 6000, 'nid', 1),
               (v_decl, 'Sample Son of ' || v_emp.employee_no, 'son',
                DATE '2000-01-01', 4000, 'nid', 2);
      ELSE
        INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind, sort_order)
        VALUES (v_decl, 'Sample Mother of ' || v_emp.employee_no, 'mother',
                DATE '1950-01-01', 10000, 'nid', 1);
      END IF;

      UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_decl;

      PERFORM set_config('app.user_id', v_checker::text, true);
      UPDATE hr.nominee_declarations SET status = 'verified' WHERE id = v_decl;
    END LOOP;
  END LOOP;
END
$$;

COMMIT;
