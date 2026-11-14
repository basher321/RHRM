-- t20_designations: all 15 general designation codes exist; rank_order is unique;
-- every default_grade_no is NULL or 1-20; all have grade_confirmed = false.
-- Read-only; needs no session values.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
DECLARE
  c_general constant text[] := ARRAY['md', 'dmd', 'gm', 'dgm', 'agm', 'spo', 'po', 'so',
                                     'officer', 'officer_cash', 'cashier', 'supervisor',
                                     'deo', 'office_assistant', 'security_guard'];
  v_missing text;
  v_bad     text;
  v_count   int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT string_agg(code, ', ') INTO v_missing
    FROM unnest(c_general) AS code
   WHERE NOT EXISTS (SELECT 1 FROM hr.designations d WHERE d.desig_code = code);
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 't20_designations failed: missing general designation(s): % (run migrate.ps1 -Seed)', v_missing;
  END IF;

  SELECT count(*) - count(DISTINCT rank_order) INTO v_count FROM hr.designations;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't20_designations failed: rank_order is not unique (% duplicate(s))', v_count;
  END IF;

  SELECT string_agg(desig_code, ', ') INTO v_bad
    FROM hr.designations
   WHERE default_grade_no IS NOT NULL AND default_grade_no NOT BETWEEN 1 AND 20;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 't20_designations failed: default_grade_no outside 1-20 for: %', v_bad;
  END IF;

  SELECT string_agg(desig_code, ', ') INTO v_bad FROM hr.designations WHERE grade_confirmed;
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 't20_designations failed: grade_confirmed is true for: %', v_bad;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't20_designations failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't20_designations failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t20_designations
