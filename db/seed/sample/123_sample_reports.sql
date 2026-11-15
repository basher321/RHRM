-- 123_sample_reports.sql
-- SAMPLE authorised signature numbers and saved ad-hoc reports. Development data only.
--
-- Signatures go through the normal maker-checker rules: sample_hr_maker (hrd_officer:
-- create on employee_records) creates a draft, sample_hr_checker (super_admin, given by
-- 108_sample_service_events.sql) issues it. Up to 5 sample employees whose current status
-- kind is 'active' and who have no signature row yet get one, valid from the 1st of the
-- current month.
-- Saved reports belong to sample_hr_maker on the 'employees' dataset:
--   'Sample - branch employees by joining date' (private) and
--   'Sample - officers joined since 2015' (shared).
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after 105, 107, 108 and the seed
-- db/seed/023_reports.sql.
-- Safe to run more than once: employees that already have a signature row are skipped,
-- and saved reports are unique per owner and name.

BEGIN;

DO $$
DECLARE
  v_maker   uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_maker');
  v_checker uuid := (SELECT id FROM hr.app_users WHERE username = 'sample_hr_checker');
  v_from    date := date_trunc('month', current_date)::date;
  v_id      uuid;
  r         record;
BEGIN
  IF v_maker IS NULL OR v_checker IS NULL THEN
    RAISE EXCEPTION '123_sample_reports: sample users are missing (run 105, 107 and 108 first)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.adhoc_datasets WHERE dataset_code = 'employees') THEN
    RAISE EXCEPTION '123_sample_reports: ad-hoc datasets are missing (run seed/023_reports.sql first)';
  END IF;

  -- Authorised signatures: draft by the maker, issued by the checker.
  FOR r IN
    SELECT e.id
      FROM hr.employees e
      JOIN hr.employment_statuses st ON st.id = e.current_status_id AND st.status_kind = 'active'
     WHERE e.is_sample
       AND NOT EXISTS (SELECT 1 FROM hr.authorised_signatures s WHERE s.employee_id = e.id)
     ORDER BY e.employee_no
     LIMIT 5
  LOOP
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.authorised_signatures (employee_id, valid_from, created_by)
    VALUES (r.id, v_from, v_maker)
    RETURNING id INTO v_id;
    PERFORM set_config('app.user_id', v_checker::text, true);
    UPDATE hr.authorised_signatures SET status = 'active' WHERE id = v_id;
  END LOOP;

  -- Saved ad-hoc reports.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.saved_reports (owner_user_id, dataset_id, name, definition, is_shared)
  SELECT v_maker, d.id, x.name, x.definition, x.is_shared
    FROM hr.adhoc_datasets d
    CROSS JOIN (VALUES
      ('Sample - branch employees by joining date',
       '{"columns":["employee_no","name_en","designation_short_name","office_name_en","joining_date"],
         "filters":[{"column":"office_name_en","op":"contains","value":"Branch"}],
         "match":"all",
         "sort":[{"column":"joining_date","dir":"asc"}]}'::jsonb,
       false),
      ('Sample - officers joined since 2015',
       '{"columns":["employee_no","name_en","designation_short_name","office_name_en","joining_date","status_name_en"],
         "filters":[{"column":"joining_date","op":">=","value":"2015-01-01"},
                    {"column":"status_name_en","op":"not_null"}],
         "match":"all",
         "sort":[{"column":"designation_short_name","dir":"asc"},{"column":"employee_no","dir":"asc"}]}'::jsonb,
       true)
    ) AS x (name, definition, is_shared)
   WHERE d.dataset_code = 'employees'
  ON CONFLICT (owner_user_id, name) DO NOTHING;
END
$$;

COMMIT;
