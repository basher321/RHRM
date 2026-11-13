-- t04_audit: an UPDATE on hr.system_parameters writes exactly one audit.log row with
-- the session's user_id, action 'update' and param_value in changed_columns; rakub_app
-- cannot insert, update or delete audit.log directly. Also covers the app.user_id edge
-- cases: empty -> NULL user_id, not a uuid -> error.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
DECLARE
  c_user   constant uuid := '11111111-2222-4333-8444-555555555555';
  v_req    text := 't04-' || gen_random_uuid()::text;
  v_id     uuid;
  v_count  int;
  v_log    audit.log%ROWTYPE;
  v_denied boolean;
BEGIN
  SELECT id INTO v_id
    FROM hr.system_parameters
   WHERE param_key = 'password_min_length'
   ORDER BY effective_from
   LIMIT 1;
  IF v_id IS NULL THEN
    RAISE EXCEPTION 't04_audit failed: seed row password_min_length not found (run migrate.ps1 -Seed)';
  END IF;

  -- Normal case: user id, IP and request id are recorded.
  PERFORM set_config('app.user_id', c_user::text, true);
  PERFORM set_config('app.client_ip', '127.0.0.1', true);
  PERFORM set_config('app.request_id', v_req, true);

  UPDATE hr.system_parameters SET param_value = '12' WHERE id = v_id;

  SELECT count(*) INTO v_count FROM audit.log WHERE request_id = v_req;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't04_audit failed: expected 1 audit row, found %', v_count;
  END IF;

  SELECT * INTO v_log FROM audit.log WHERE request_id = v_req;
  IF v_log.user_id IS DISTINCT FROM c_user THEN
    RAISE EXCEPTION 't04_audit failed: audit user_id is %, expected %', v_log.user_id, c_user;
  END IF;
  IF v_log.action <> 'update' THEN
    RAISE EXCEPTION 't04_audit failed: audit action is %, expected update', v_log.action;
  END IF;
  IF v_log.table_name <> 'hr.system_parameters' OR v_log.row_id IS DISTINCT FROM v_id THEN
    RAISE EXCEPTION 't04_audit failed: audit row points at %/%', v_log.table_name, v_log.row_id;
  END IF;
  IF NOT ('param_value' = ANY (coalesce(v_log.changed_columns, '{}'))) THEN
    RAISE EXCEPTION 't04_audit failed: param_value missing from changed_columns %', v_log.changed_columns;
  END IF;
  IF v_log.client_ip IS DISTINCT FROM '127.0.0.1' THEN
    RAISE EXCEPTION 't04_audit failed: client_ip is %', v_log.client_ip;
  END IF;

  -- Edge case: app.user_id empty -> audit row with NULL user_id, no error.
  v_req := 't04-' || gen_random_uuid()::text;
  PERFORM set_config('app.request_id', v_req, true);
  PERFORM set_config('app.user_id', '', true);
  UPDATE hr.system_parameters SET param_value = '13' WHERE id = v_id;
  SELECT * INTO v_log FROM audit.log WHERE request_id = v_req;
  IF NOT FOUND OR v_log.user_id IS NOT NULL THEN
    RAISE EXCEPTION 't04_audit failed: with empty app.user_id expected an audit row with NULL user_id';
  END IF;

  -- Edge case: app.user_id not a uuid -> the statement fails.
  v_denied := false;
  BEGIN
    PERFORM set_config('app.user_id', 'abc', true);
    UPDATE hr.system_parameters SET param_value = '14' WHERE id = v_id;
  EXCEPTION WHEN invalid_parameter_value THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 't04_audit failed: app.user_id = abc did not raise an error';
  END IF;

  -- Direct changes to audit.log are refused.
  v_denied := false;
  BEGIN
    INSERT INTO audit.log (table_name, action) VALUES ('t04', 'insert');
  EXCEPTION WHEN insufficient_privilege THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 't04_audit failed: direct INSERT into audit.log was not denied';
  END IF;

  v_denied := false;
  BEGIN
    UPDATE audit.log SET table_name = table_name WHERE id = v_log.id;
  EXCEPTION WHEN insufficient_privilege THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 't04_audit failed: direct UPDATE of audit.log was not denied';
  END IF;

  v_denied := false;
  BEGIN
    DELETE FROM audit.log WHERE id = v_log.id;
  EXCEPTION WHEN insufficient_privilege THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 't04_audit failed: direct DELETE from audit.log was not denied';
  END IF;
END
$$;

ROLLBACK;
\echo OK t04_audit
