-- t12_one_ho: a second active head_office fails with check_violation (23514) from
-- hr.check_office_parent.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000012';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't12_one_ho';

DO $$
DECLARE
  v_ho    uuid;
  v_state text;
  v_msg   text;
BEGIN
  -- Make sure exactly one active head office exists.
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T12-HO', 'T12 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T12-HO2', 'T12 Second Head Office', 'head_office');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't12_one_ho failed: a second active head_office was inserted';
  ELSIF v_state <> '23514' OR position('active head_office' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't12_one_ho failed: expected check_violation about the active head_office, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't12_one_ho failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't12_one_ho failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t12_one_ho
