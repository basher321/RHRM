-- t03_updated_at: updating a hr.system_parameters row changes updated_at.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
DECLARE
  v_id     uuid;
  v_before timestamptz;
  v_after  timestamptz;
BEGIN
  SELECT id, updated_at INTO v_id, v_before
    FROM hr.system_parameters
   WHERE param_key = 'session_timeout_minutes'
   ORDER BY effective_from
   LIMIT 1;
  IF v_id IS NULL THEN
    RAISE EXCEPTION 't03_updated_at failed: seed row session_timeout_minutes not found (run migrate.ps1 -Seed)';
  END IF;

  UPDATE hr.system_parameters
     SET description_en = description_en || ' (t03)'
   WHERE id = v_id
  RETURNING updated_at INTO v_after;

  IF v_after IS DISTINCT FROM now() OR v_after = v_before THEN
    RAISE EXCEPTION 't03_updated_at failed: updated_at was % before and % after the update', v_before, v_after;
  END IF;
END
$$;

ROLLBACK;
\echo OK t03_updated_at
