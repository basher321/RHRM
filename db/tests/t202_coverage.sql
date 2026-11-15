-- t202_coverage: the seeded report catalogue is complete and working.
--   * hr.report_coverage() returns no rows: every catalogue source view or function
--     exists and every resource_code is known.
--   * Every catalogue resource_code exists in hr.resources.
--   * Edge case: a catalogue row added inside the test that points to a missing view
--     (hr.v_t202_missing) is listed by hr.report_coverage() as 'missing view ...'; it is
--     the only row listed.
-- Needs the seed db/seed/023_reports.sql and every source view of steps 05-22.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't202_coverage';

DO $$
DECLARE
  v_sa      uuid;
  v_count   integer;
  v_list    text;
  v_problem text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't202_coverage failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT count(*) INTO v_count FROM hr.report_catalogue;
  IF v_count = 0 THEN
    RAISE EXCEPTION 't202_coverage failed: the report catalogue is empty (run migrate.ps1 -Seed)';
  END IF;

  -- The seeded catalogue has full coverage.
  SELECT count(*), string_agg(c.report_code || ' ' || c.problem, '; ' ORDER BY c.report_code)
    INTO v_count, v_list
    FROM hr.report_coverage() c;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't202_coverage failed: report_coverage() returned % row(s): %', v_count, v_list;
  END IF;

  -- Every resource_code exists.
  SELECT count(*), string_agg(c.report_code || ' -> ' || c.resource_code, '; ' ORDER BY c.report_code)
    INTO v_count, v_list
    FROM hr.report_catalogue c
   WHERE NOT EXISTS (SELECT 1 FROM hr.resources r WHERE r.resource_code = c.resource_code);
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't202_coverage failed: % catalogue row(s) with an unknown resource_code: %', v_count, v_list;
  END IF;

  -- A row pointing to a missing view is reported.
  INSERT INTO hr.report_catalogue (report_code, name_en, spec_ref, source_kind, source_object, resource_code)
  VALUES ('t202_missing', 'T202 missing view', 'T202 test row', 'view', 'hr.v_t202_missing', 'reports');
  SELECT count(*) INTO v_count FROM hr.report_coverage();
  SELECT c.problem INTO v_problem FROM hr.report_coverage() c WHERE c.report_code = 't202_missing';
  IF v_count <> 1 OR v_problem IS NULL OR v_problem NOT LIKE 'missing view%' THEN
    RAISE EXCEPTION 't202_coverage failed: with a row pointing to hr.v_t202_missing, report_coverage() returned % row(s) and problem [%], expected exactly that row as missing view',
      v_count, v_problem;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't202_coverage failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't202_coverage failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t202_coverage
