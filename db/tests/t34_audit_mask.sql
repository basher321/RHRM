-- t34_audit_mask: after a password_hash change, the audit.log row shows '***' for
-- password_hash in both old_data and new_data.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't34_audit_mask';

DO $$
DECLARE
  v_sa    uuid;
  v_user  uuid;
  v_log   audit.log%ROWTYPE;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't34_audit_mask failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t34_user', 'T34 User', '$argon2id$t34-old') RETURNING id INTO v_user;
  UPDATE hr.app_users SET password_hash = '$argon2id$t34-new' WHERE id = v_user;

  SELECT * INTO v_log
    FROM audit.log
   WHERE table_name = 'hr.app_users' AND row_id = v_user AND action = 'update'
   ORDER BY id DESC
   LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 't34_audit_mask failed: no audit.log row for the password change';
  END IF;
  IF v_log.old_data ->> 'password_hash' IS DISTINCT FROM '***' THEN
    RAISE EXCEPTION 't34_audit_mask failed: old_data.password_hash is %, expected ***', v_log.old_data ->> 'password_hash';
  END IF;
  IF v_log.new_data ->> 'password_hash' IS DISTINCT FROM '***' THEN
    RAISE EXCEPTION 't34_audit_mask failed: new_data.password_hash is %, expected ***', v_log.new_data ->> 'password_hash';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't34_audit_mask failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't34_audit_mask failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t34_audit_mask
