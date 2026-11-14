-- 106_sample_background.sql
-- SAMPLE background rows for the 40 sample employees of 105_sample_employees.sql
-- (is_sample employees only). Development data only; every name is clearly fictitious.
--   Education: SSC (birth year + 16) and HSC (+ 18) for all; Bachelor (Hons) (+ 22) for
--     even-numbered employees; Masters (+ 23) for every fifth. GPA results from 2001
--     (SSC) / 2003 (HSC) / 2006 (degrees), division or class before that.
--   JAIBB part_1 for every fourth employee (passed on the 1st of June, 2 years after
--     joining).
--   Prior experience for every fifth employee (numbers 2, 7, 12, ...) when there is room
--     before the joining date.
--   1 sibling each, a second for every third employee.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105_sample_employees.sql and
-- db/seed/006_education_masters.sql. Safe to run more than once: a row of the same kind
-- for the same employee is skipped. UTF-8 without a byte-order mark.

BEGIN;

DO $$
DECLARE
  c_boards  constant text[] := ARRAY['rajshahi', 'dhaka', 'dinajpur', 'jashore', 'cumilla',
                                     'mymensingh', 'chattogram', 'barishal', 'sylhet'];
  c_groups  constant text[] := ARRAY['Science', 'Commerce', 'Humanities'];
  c_degrees constant text[] := ARRAY['B.Sc. (Hons)', 'B.Com. (Hons)', 'B.A. (Hons)', 'B.S.S. (Hons)'];
  c_masters constant text[] := ARRAY['M.Sc.', 'M.Com.', 'M.A.', 'M.S.S.'];
  e         record;
  i         int;
  v_nn      text;
  v_nn_bn   text;
  v_dob_y   int;
  v_join_y  int;
  v_board   uuid;
  v_year    int;
  v_from    date;
  v_to      date;
  v_ssc     uuid := (SELECT id FROM hr.exam_levels WHERE level_code = 'ssc');
  v_hsc     uuid := (SELECT id FROM hr.exam_levels WHERE level_code = 'hsc');
  v_hons    uuid := (SELECT id FROM hr.exam_levels WHERE level_code = 'bachelor_hons');
  v_msc     uuid := (SELECT id FROM hr.exam_levels WHERE level_code = 'masters');
BEGIN
  IF v_ssc IS NULL THEN
    RAISE EXCEPTION '106_sample_background: exam levels are missing (run migrate.ps1 -Seed first)';
  END IF;

  FOR e IN
    SELECT id, employee_no, date_of_birth, joining_date
      FROM hr.employees
     WHERE is_sample AND employee_no LIKE 'SMP-E-%'
     ORDER BY employee_no
  LOOP
    i        := substring(e.employee_no FROM 7)::int;
    v_nn     := lpad(i::text, 2, '0');
    v_nn_bn  := translate(v_nn, '0123456789', '০১২৩৪৫৬৭৮৯');
    v_dob_y  := extract(year FROM e.date_of_birth)::int;
    v_join_y := extract(year FROM e.joining_date)::int;
    SELECT id INTO v_board FROM hr.education_boards
     WHERE board_code = c_boards[1 + (i % array_length(c_boards, 1))];

    -- SSC
    v_year := v_dob_y + 16;
    IF NOT EXISTS (SELECT 1 FROM hr.employee_education
                    WHERE employee_id = e.id AND exam_level_id = v_ssc) THEN
      INSERT INTO hr.employee_education
        (employee_id, exam_level_id, exam_name, group_subject, institution, board_id,
         passing_year, result_type, result_text, gpa_x100, gpa_scale_x100)
      VALUES
        (e.id, v_ssc, 'SSC', c_groups[1 + (i % 3)], 'Sample High School ' || v_nn, v_board,
         v_year,
         CASE WHEN v_year >= 2001 THEN 'gpa' ELSE 'division' END,
         CASE WHEN v_year >= 2001 THEN NULL
              WHEN i % 3 = 0 THEN '2nd Division' ELSE '1st Division' END,
         CASE WHEN v_year >= 2001 THEN least(500, 350 + ((i * 13) % 151)) END,
         CASE WHEN v_year >= 2001 THEN 500 END);
    END IF;

    -- HSC
    v_year := v_dob_y + 18;
    IF NOT EXISTS (SELECT 1 FROM hr.employee_education
                    WHERE employee_id = e.id AND exam_level_id = v_hsc) THEN
      INSERT INTO hr.employee_education
        (employee_id, exam_level_id, exam_name, group_subject, institution, board_id,
         passing_year, result_type, result_text, gpa_x100, gpa_scale_x100)
      VALUES
        (e.id, v_hsc, 'HSC', c_groups[1 + (i % 3)], 'Sample College ' || v_nn, v_board,
         v_year,
         CASE WHEN v_year >= 2003 THEN 'gpa' ELSE 'division' END,
         CASE WHEN v_year >= 2003 THEN NULL
              WHEN i % 4 = 0 THEN '2nd Division' ELSE '1st Division' END,
         CASE WHEN v_year >= 2003 THEN least(500, 330 + ((i * 17) % 171)) END,
         CASE WHEN v_year >= 2003 THEN 500 END);
    END IF;

    -- Bachelor (Hons), even-numbered employees
    v_year := v_dob_y + 22;
    IF i % 2 = 0 AND NOT EXISTS (SELECT 1 FROM hr.employee_education
                                  WHERE employee_id = e.id AND exam_level_id = v_hons) THEN
      INSERT INTO hr.employee_education
        (employee_id, exam_level_id, exam_name, institution, university_name,
         passing_year, result_type, result_text, gpa_x100, gpa_scale_x100)
      VALUES
        (e.id, v_hons, c_degrees[1 + (i % 4)], 'Sample University', 'Sample University',
         v_year,
         CASE WHEN v_year >= 2006 THEN 'cgpa' ELSE 'class' END,
         CASE WHEN v_year >= 2006 THEN NULL
              WHEN i % 6 = 0 THEN '1st Class' ELSE '2nd Class' END,
         CASE WHEN v_year >= 2006 THEN least(400, 300 + ((i * 7) % 101)) END,
         CASE WHEN v_year >= 2006 THEN 400 END);
    END IF;

    -- Masters, every fifth employee
    v_year := v_dob_y + 23;
    IF i % 5 = 0 AND NOT EXISTS (SELECT 1 FROM hr.employee_education
                                  WHERE employee_id = e.id AND exam_level_id = v_msc) THEN
      INSERT INTO hr.employee_education
        (employee_id, exam_level_id, exam_name, institution, university_name,
         passing_year, result_type, result_text, gpa_x100, gpa_scale_x100)
      VALUES
        (e.id, v_msc, c_masters[1 + (i % 4)], 'Sample University', 'Sample University',
         v_year,
         CASE WHEN v_year >= 2006 THEN 'cgpa' ELSE 'class' END,
         CASE WHEN v_year >= 2006 THEN NULL ELSE '2nd Class' END,
         CASE WHEN v_year >= 2006 THEN least(400, 310 + ((i * 11) % 91)) END,
         CASE WHEN v_year >= 2006 THEN 400 END);
    END IF;

    -- JAIBB part 1, every fourth employee
    IF i % 4 = 1 AND make_date(v_join_y + 2, 6, 1) <= current_date
       AND NOT EXISTS (SELECT 1 FROM hr.employee_banking_diplomas
                        WHERE employee_id = e.id AND exam = 'jaibb' AND part = 'part_1') THEN
      INSERT INTO hr.employee_banking_diplomas (employee_id, exam, part, passed_month)
      VALUES (e.id, 'jaibb', 'part_1', make_date(v_join_y + 2, 6, 1));
    END IF;

    -- Prior experience, every fifth employee, when it fits before joining
    v_from := (e.date_of_birth + interval '22 years')::date;
    v_to   := e.joining_date - 31;
    IF i % 5 = 2 AND v_to >= v_from
       AND NOT EXISTS (SELECT 1 FROM hr.employee_prior_experience WHERE employee_id = e.id) THEN
      INSERT INTO hr.employee_prior_experience
        (employee_id, organisation, designation_text, from_date, to_date, is_government)
      VALUES
        (e.id, 'Sample Organisation ' || v_nn, 'Sample Officer', v_from, v_to, (i % 2 = 0));
    END IF;

    -- Siblings: one each, a second for every third employee
    IF NOT EXISTS (SELECT 1 FROM hr.employee_siblings
                    WHERE employee_id = e.id AND name_en = 'Sample Sibling ' || v_nn || '-1') THEN
      INSERT INTO hr.employee_siblings (employee_id, name_en, name_bn, relation, occupation)
      VALUES (e.id, 'Sample Sibling ' || v_nn || '-1', 'নমুনা ভাইবোন ' || v_nn_bn || '-১',
              CASE WHEN i % 2 = 0 THEN 'sister' ELSE 'brother' END, 'Sample occupation');
    END IF;
    IF i % 3 = 0 AND NOT EXISTS (SELECT 1 FROM hr.employee_siblings
                                  WHERE employee_id = e.id AND name_en = 'Sample Sibling ' || v_nn || '-2') THEN
      INSERT INTO hr.employee_siblings (employee_id, name_en, name_bn, relation, occupation)
      VALUES (e.id, 'Sample Sibling ' || v_nn || '-2', 'নমুনা ভাইবোন ' || v_nn_bn || '-২',
              CASE WHEN i % 2 = 0 THEN 'brother' ELSE 'sister' END, 'Sample occupation');
    END IF;
  END LOOP;
END
$$;

COMMIT;
