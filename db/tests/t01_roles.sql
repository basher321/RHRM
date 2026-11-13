-- t01_roles: rakub_app is not a superuser, owns nothing in hr or audit, and cannot
-- create objects in any schema.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
DECLARE
  v_count int;
  v_denied boolean := false;
BEGIN
  IF current_user <> 'rakub_app' THEN
    RAISE EXCEPTION 't01_roles failed: tests must run as rakub_app (running as %)', current_user;
  END IF;

  IF (SELECT rolsuper FROM pg_roles WHERE rolname = current_user) THEN
    RAISE EXCEPTION 't01_roles failed: rakub_app is a superuser';
  END IF;

  SELECT (SELECT count(*) FROM pg_namespace
           WHERE nspname IN ('hr', 'audit') AND nspowner = 'rakub_app'::regrole)
       + (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
           WHERE n.nspname IN ('hr', 'audit') AND c.relowner = 'rakub_app'::regrole)
       + (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
           WHERE n.nspname IN ('hr', 'audit') AND p.proowner = 'rakub_app'::regrole)
       + (SELECT count(*) FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
           WHERE n.nspname IN ('hr', 'audit') AND t.typowner = 'rakub_app'::regrole)
    INTO v_count;
  IF v_count > 0 THEN
    RAISE EXCEPTION 't01_roles failed: rakub_app owns % object(s) in hr or audit', v_count;
  END IF;

  SELECT count(*) INTO v_count
    FROM pg_namespace
   WHERE nspname NOT LIKE 'pg_temp_%' AND nspname NOT LIKE 'pg_toast_temp_%'
     AND has_schema_privilege('rakub_app', oid, 'CREATE');
  IF v_count > 0 THEN
    RAISE EXCEPTION 't01_roles failed: rakub_app has CREATE on % schema(s)', v_count;
  END IF;

  BEGIN
    EXECUTE 'CREATE TABLE hr.x (id int)';
  EXCEPTION WHEN insufficient_privilege THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 't01_roles failed: CREATE TABLE hr.x was not denied';
  END IF;
END
$$;

ROLLBACK;
\echo OK t01_roles
