-- t19_money_types: every column in schema hr whose name ends in _poisha is BIGINT, and
-- every column ending in _bps is INTEGER. Read from pg_catalog (tables and views), so it
-- also guards columns added by later steps. Read-only; needs no session values.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
DECLARE
  v_bad   text;
  v_count int;
  v_state text;
  v_msg   text;
BEGIN
  SELECT string_agg(format('%s.%s (%s)', c.relname, a.attname, format_type(a.atttypid, a.atttypmod)),
                    ', ' ORDER BY c.relname, a.attname)
    INTO v_bad
    FROM pg_catalog.pg_attribute a
    JOIN pg_catalog.pg_class     c ON c.oid = a.attrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'hr'
     AND c.relkind IN ('r', 'p', 'v', 'm', 'f')
     AND a.attnum > 0 AND NOT a.attisdropped
     AND ((a.attname LIKE '%\_poisha' AND a.atttypid <> 'bigint'::regtype)
       OR (a.attname LIKE '%\_bps'    AND a.atttypid <> 'integer'::regtype));
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 't19_money_types failed: wrong type for money or rate column(s): %', v_bad;
  END IF;

  -- Guard against a vacuous pass: the step-03 money and rate columns must be found.
  SELECT count(*) INTO v_count
    FROM pg_catalog.pg_attribute a
    JOIN pg_catalog.pg_class     c ON c.oid = a.attrelid
    JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'hr' AND c.relkind = 'r'
     AND a.attnum > 0 AND NOT a.attisdropped
     AND (a.attname LIKE '%\_poisha' OR a.attname LIKE '%\_bps');
  IF v_count < 5 THEN
    RAISE EXCEPTION 't19_money_types failed: expected at least 5 _poisha/_bps columns in hr tables, found %', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't19_money_types failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't19_money_types failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t19_money_types
