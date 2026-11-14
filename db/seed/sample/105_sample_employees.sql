-- 105_sample_employees.sql
-- 40 SAMPLE employees for development only. Not real RAKUB staff: every name is
-- "Sample Employee NN" / "নমুনা কর্মী NN" with sample parents, no NID, E-TIN or phone.
-- Spread over the sample offices of 101_sample_offices.sql:
--   Head Office 4 (sample departments), 2 divisions x 2, 4 zones x 2, 8 branches x 3.
-- Each employee gets a name, a permanent and a mailing address, one posting (from the
-- joining date) and status history: 36 employed, 2 on PRL, 2 suspended.
-- is_sample = true and employee_no 'SMP-E-NNN' on every employee.
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 101_sample_offices.sql.
-- Safe to run more than once: an existing employee or child row is skipped (NOT EXISTS
-- rather than ON CONFLICT, so the file-number trigger never runs for a skipped row).
-- UTF-8 without a byte-order mark.

BEGIN;

DO $$
DECLARE
  c_office  constant text[] := ARRAY[
    'HO-0001',   'HO-0001',   'HO-0001',   'HO-0001',
    'SMP-DV-01', 'SMP-DV-01', 'SMP-DV-02', 'SMP-DV-02',
    'SMP-ZN-01', 'SMP-ZN-01', 'SMP-ZN-02', 'SMP-ZN-02',
    'SMP-ZN-03', 'SMP-ZN-03', 'SMP-ZN-04', 'SMP-ZN-04',
    'SMP-BR-01', 'SMP-BR-01', 'SMP-BR-01', 'SMP-BR-02', 'SMP-BR-02', 'SMP-BR-02',
    'SMP-BR-03', 'SMP-BR-03', 'SMP-BR-03', 'SMP-BR-04', 'SMP-BR-04', 'SMP-BR-04',
    'SMP-BR-05', 'SMP-BR-05', 'SMP-BR-05', 'SMP-BR-06', 'SMP-BR-06', 'SMP-BR-06',
    'SMP-BR-07', 'SMP-BR-07', 'SMP-BR-07', 'SMP-BR-08', 'SMP-BR-08', 'SMP-BR-08'];
  c_dept    constant text[] := ARRAY['SMP-HRD', 'SMP-ICT', 'SMP-ACCOUNTS', 'SMP-ICC'];
  c_desig   constant text[] := ARRAY[
    'gm', 'dgm', 'agm', 'programmer',
    'gm', 'spo', 'gm', 'spo',
    'agm', 'so', 'agm', 'so', 'agm', 'so', 'agm', 'so',
    'po', 'so', 'cashier', 'po', 'so', 'officer',
    'po', 'so', 'cashier', 'po', 'so', 'officer',
    'po', 'so', 'cashier', 'po', 'so', 'officer',
    'po', 'so', 'cashier', 'po', 'so', 'officer'];
  c_post    constant text[] := ARRAY[
    'head_of_department', 'head_of_department', 'desk_officer', 'desk_officer',
    'divisional_gm', 'desk_officer', 'divisional_gm', 'desk_officer',
    'zm', 'field_officer', 'zm', 'field_officer', 'zm', 'field_officer', 'zm', 'field_officer',
    'manager', 'second_officer', 'cashier', 'manager', 'second_officer', 'field_officer',
    'manager', 'second_officer', 'cashier', 'manager', 'second_officer', 'field_officer',
    'manager', 'second_officer', 'cashier', 'manager', 'second_officer', 'field_officer',
    'manager', 'second_officer', 'cashier', 'manager', 'second_officer', 'field_officer'];
  c_blood   constant text[] := ARRAY['A+', 'B+', 'O+', 'AB+', 'A-', 'B-', 'O-', 'AB-'];
  c_prl       constant int[] := ARRAY[9, 21];
  c_suspended constant int[] := ARRAY[15, 33];
  c_suspended_from constant date := '2026-06-01';

  i          int;
  v_nn       text;     -- '01'..'40'
  v_nn_bn    text;     -- Bengali digits
  v_no       text;
  v_emp      uuid;
  v_office   hr.offices%ROWTYPE;
  v_dept     uuid;
  v_dob      date;
  v_join     date;
  v_prl      date;
  v_married  boolean;
  v_employed uuid := (SELECT id FROM hr.employment_statuses WHERE status_code = 'employed');
  v_prl_st   uuid := (SELECT id FROM hr.employment_statuses WHERE status_code = 'prl');
  v_susp_st  uuid := (SELECT id FROM hr.employment_statuses WHERE status_code = 'suspended');
BEGIN
  IF NOT EXISTS (SELECT 1 FROM hr.offices WHERE office_code = 'SMP-BR-08') THEN
    RAISE EXCEPTION '105_sample_employees: sample offices are missing (run 101_sample_offices.sql first)';
  END IF;

  FOR i IN 1..40 LOOP
    v_nn    := lpad(i::text, 2, '0');
    v_nn_bn := translate(v_nn, '0123456789', '০১২৩৪৫৬৭৮৯');
    v_no    := 'SMP-E-' || lpad(i::text, 3, '0');
    SELECT * INTO v_office FROM hr.offices WHERE office_code = c_office[i];
    v_dept  := CASE WHEN i <= 4
                    THEN (SELECT id FROM hr.departments WHERE dept_code = c_dept[i]) END;

    -- PRL employees were born early enough to be on PRL today; others between 1968 and 1997.
    IF i = ANY (c_prl) THEN
      v_dob := make_date(1967, 1 + (i % 6), 10);
    ELSE
      v_dob := make_date(1968 + ((i * 7) % 30), 1 + (i % 12), 1 + ((i * 3) % 28));
    END IF;
    v_join    := make_date(least(extract(year FROM v_dob)::int + 22 + (i % 9), 2024),
                           1 + ((i * 5) % 12), 1 + (i % 28));
    v_married := (i % 3 <> 0);

    -- Employee
    SELECT id INTO v_emp FROM hr.employees WHERE employee_no = v_no;
    IF v_emp IS NULL THEN
      INSERT INTO hr.employees
        (employee_no, file_post_code, date_of_birth, dob_source, gender, religion_id,
         blood_group, marital_status, home_district_id, languages, joining_date,
         appointed_office_id, is_sample)
      VALUES
        (v_no, '9' || lpad(i::text, 3, '0'), v_dob, 'ssc',
         CASE WHEN i % 4 = 0 THEN 'female' ELSE 'male' END,
         (SELECT id FROM hr.religions
           WHERE religion_code = CASE WHEN i % 10 = 0 THEN 'hinduism' ELSE 'islam' END),
         c_blood[1 + (i % 8)],
         CASE WHEN v_married THEN 'married' ELSE 'single' END,
         v_office.geo_district_id, ARRAY['Bangla', 'English'], v_join,
         v_office.id, true)
      RETURNING id INTO v_emp;
    END IF;

    -- Name, valid from birth
    IF NOT EXISTS (SELECT 1 FROM hr.employee_names WHERE employee_id = v_emp) THEN
      INSERT INTO hr.employee_names
        (employee_id, name_en, name_bn, father_name_en, father_name_bn,
         mother_name_en, mother_name_bn, effective_from)
      VALUES
        (v_emp, 'Sample Employee ' || v_nn, 'নমুনা কর্মী ' || v_nn_bn,
         'Sample Father ' || v_nn, 'নমুনা পিতা ' || v_nn_bn,
         'Sample Mother ' || v_nn, 'নমুনা মাতা ' || v_nn_bn,
         v_dob);
    END IF;

    -- Permanent and mailing addresses, from the joining date
    IF NOT EXISTS (SELECT 1 FROM hr.employee_addresses
                    WHERE employee_id = v_emp AND address_kind = 'permanent') THEN
      INSERT INTO hr.employee_addresses
        (employee_id, address_kind, line_en, line_bn, geo_district_id, effective_from)
      VALUES
        (v_emp, 'permanent', 'Sample Village ' || v_nn, 'নমুনা গ্রাম ' || v_nn_bn,
         v_office.geo_district_id, v_join);
    END IF;
    IF NOT EXISTS (SELECT 1 FROM hr.employee_addresses
                    WHERE employee_id = v_emp AND address_kind = 'mailing') THEN
      INSERT INTO hr.employee_addresses
        (employee_id, address_kind, line_en, geo_district_id, effective_from)
      VALUES
        (v_emp, 'mailing', 'C/O ' || v_office.name_en, v_office.geo_district_id, v_join);
    END IF;

    -- Posting since joining (the refresh trigger fills current_*)
    IF NOT EXISTS (SELECT 1 FROM hr.employee_postings WHERE employee_id = v_emp) THEN
      INSERT INTO hr.employee_postings
        (employee_id, office_id, department_id, designation_id, post_id, source, effective_from)
      VALUES
        (v_emp, v_office.id, v_dept,
         (SELECT id FROM hr.designations WHERE desig_code = c_desig[i]),
         (SELECT id FROM hr.posts WHERE post_code = c_post[i]),
         'appointment', v_join);
    END IF;

    -- Status history
    IF NOT EXISTS (SELECT 1 FROM hr.employee_status_history WHERE employee_id = v_emp) THEN
      IF i = ANY (c_prl) THEN
        SELECT prl_start_date INTO v_prl FROM hr.employees WHERE id = v_emp;
        INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from, effective_to)
        VALUES (v_emp, v_employed, v_join, v_prl);
        INSERT INTO hr.employee_status_history (employee_id, status_id, reason, effective_from)
        VALUES (v_emp, v_prl_st, 'Sample: post-retirement leave', v_prl);
      ELSIF i = ANY (c_suspended) THEN
        INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from, effective_to)
        VALUES (v_emp, v_employed, v_join, c_suspended_from);
        INSERT INTO hr.employee_status_history (employee_id, status_id, reason, effective_from)
        VALUES (v_emp, v_susp_st, 'Sample: suspension', c_suspended_from);
      ELSE
        INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
        VALUES (v_emp, v_employed, v_join);
      END IF;
    END IF;
  END LOOP;
END
$$;

COMMIT;
