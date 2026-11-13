-- t08_no_delete: rakub_app cannot DELETE from hr.system_parameters and cannot call
-- hr.attach_standard_triggers.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
DECLARE
  v_denied boolean;
BEGIN
  v_denied := false;
  BEGIN
    DELETE FROM hr.system_parameters WHERE param_key = 't08_no_such_key';
  EXCEPTION WHEN insufficient_privilege THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 't08_no_delete failed: DELETE on hr.system_parameters was not denied';
  END IF;

  v_denied := false;
  BEGIN
    PERFORM hr.attach_standard_triggers('hr.system_parameters'::regclass);
  EXCEPTION WHEN insufficient_privilege THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 't08_no_delete failed: rakub_app was able to call hr.attach_standard_triggers';
  END IF;
END
$$;

ROLLBACK;
\echo OK t08_no_delete
