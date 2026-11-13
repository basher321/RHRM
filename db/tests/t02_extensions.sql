-- t02_extensions: pgcrypto, pg_trgm and btree_gist are installed; schemas hr and audit exist.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
DECLARE
  v_name text;
BEGIN
  FOREACH v_name IN ARRAY ARRAY['pgcrypto', 'pg_trgm', 'btree_gist'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = v_name) THEN
      RAISE EXCEPTION 't02_extensions failed: extension % is not installed', v_name;
    END IF;
  END LOOP;

  FOREACH v_name IN ARRAY ARRAY['hr', 'audit'] LOOP
    IF NOT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = v_name) THEN
      RAISE EXCEPTION 't02_extensions failed: schema % does not exist', v_name;
    END IF;
  END LOOP;
END
$$;

ROLLBACK;
\echo OK t02_extensions
