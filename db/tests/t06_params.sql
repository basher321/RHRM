-- t06_params: hr.param returns the seeded value; a future-dated row is returned only
-- for that future date; an unknown key, or a date before the first effective_from,
-- raises an error naming the key.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
DECLARE
  v_future date := current_date + 30;
  v_raised boolean;
  v_msg    text;
BEGIN
  IF hr.param('session_timeout_minutes') IS DISTINCT FROM '15' THEN
    RAISE EXCEPTION 't06_params failed: session_timeout_minutes is %, expected 15 (run migrate.ps1 -Seed)',
      hr.param('session_timeout_minutes');
  END IF;

  INSERT INTO hr.system_parameters
    (param_key, category, value_type, param_value, effective_from, description_en)
  VALUES
    ('session_timeout_minutes', 'security', 'integer', '20', v_future, 't06 future value');

  IF hr.param('session_timeout_minutes') <> '15' THEN
    RAISE EXCEPTION 't06_params failed: future-dated value returned for today';
  END IF;
  IF hr.param('session_timeout_minutes', v_future) <> '20' THEN
    RAISE EXCEPTION 't06_params failed: future-dated value not returned for %', v_future;
  END IF;
  IF hr.param('session_timeout_minutes', v_future - 1) <> '15' THEN
    RAISE EXCEPTION 't06_params failed: future-dated value returned the day before it starts';
  END IF;

  v_raised := false;
  BEGIN
    PERFORM hr.param('t06_no_such_key');
  EXCEPTION WHEN no_data_found THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
    v_raised := position('t06_no_such_key' IN v_msg) > 0;
  END;
  IF NOT v_raised THEN
    RAISE EXCEPTION 't06_params failed: unknown key did not raise an error naming the key';
  END IF;

  v_raised := false;
  BEGIN
    PERFORM hr.param('session_timeout_minutes', DATE '1999-12-31');
  EXCEPTION WHEN no_data_found THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
    v_raised := position('session_timeout_minutes' IN v_msg) > 0;
  END;
  IF NOT v_raised THEN
    RAISE EXCEPTION 't06_params failed: date before first effective_from did not raise an error naming the key';
  END IF;
END
$$;

ROLLBACK;
\echo OK t06_params
