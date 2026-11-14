-- t24_master_rules: rakub_app can insert and deactivate a designation (the row stays
-- readable); DELETE fails with permission denied (42501); the insert wrote an
-- audit.log row carrying the session's user_id.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000024';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't24_master_rules';

DO $$
DECLARE
  c_user  constant uuid := '00000000-0000-4000-8000-000000000024';
  v_id    uuid;
  v_rank  smallint;
  v_count int;
  v_state text;
  v_msg   text;
BEGIN
  SELECT coalesce(max(rank_order), 0) + 1 INTO v_rank FROM hr.designations;

  INSERT INTO hr.designations (desig_code, short_name, name_en, staff_category, rank_order)
  VALUES ('t24_desig', 'T24', 'T24 Designation', 'staff', v_rank)
  RETURNING id INTO v_id;

  SELECT count(*) INTO v_count
    FROM audit.log
   WHERE table_name = 'hr.designations' AND row_id = v_id AND action = 'insert'
     AND user_id = c_user;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't24_master_rules failed: expected 1 insert audit row with the session user_id, found %', v_count;
  END IF;

  UPDATE hr.designations SET is_active = false WHERE id = v_id;
  IF NOT EXISTS (SELECT 1 FROM hr.designations WHERE id = v_id AND NOT is_active) THEN
    RAISE EXCEPTION 't24_master_rules failed: the deactivated designation is not readable';
  END IF;

  v_state := NULL;
  BEGIN
    DELETE FROM hr.designations WHERE id = v_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't24_master_rules failed: DELETE on hr.designations succeeded';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't24_master_rules failed: DELETE expected permission denied (42501), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't24_master_rules failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't24_master_rules failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t24_master_rules
