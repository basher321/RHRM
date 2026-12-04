-- t233_company_images: signature slots and seal categories are checked against the design's
-- lists, empty lists are refused, and a deactivated row is kept (no delete).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't233_company_images';

DO $$
DECLARE
  v_sa    uuid;
  v_sig   uuid;
  v_n     integer;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  PERFORM set_config('app.user_id', v_sa::text, true);

  INSERT INTO hr.company_signatures (position_en, person_name, storage_key, mime, slots)
  VALUES ('Manager', 'T233', 'ab/cd/t233', 'image/png', ARRAY['Prepared by', 'Approved by'])
  RETURNING id INTO v_sig;

  BEGIN
    INSERT INTO hr.company_signatures (position_en, storage_key, mime, slots)
    VALUES ('Manager', 'ab/cd/t233', 'image/png', ARRAY['Somewhere else']);
    RAISE EXCEPTION 't233_company_images failed: unknown slot accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO hr.company_signatures (position_en, storage_key, mime, slots)
    VALUES ('Manager', 'ab/cd/t233', 'image/png', ARRAY[]::text[]);
    RAISE EXCEPTION 't233_company_images failed: empty slots accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO hr.company_seals (name_en, storage_key, mime, categories)
    VALUES ('Seal', 'ab/cd/t233', 'image/gif', ARRAY['Letter']);
    RAISE EXCEPTION 't233_company_images failed: gif accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    INSERT INTO hr.company_seals (name_en, storage_key, mime, categories)
    VALUES ('Seal', 'ab/cd/t233', 'image/png', ARRAY['Letter', 'Envelope']);
    RAISE EXCEPTION 't233_company_images failed: unknown category accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  INSERT INTO hr.company_seals (name_en, storage_key, mime, categories)
  VALUES ('Official seal', 'ab/cd/t233', 'image/png', ARRAY['Letter', 'Report']);

  UPDATE hr.company_signatures SET is_active = false WHERE id = v_sig;
  BEGIN
    DELETE FROM hr.company_signatures WHERE id = v_sig;
    RAISE EXCEPTION 't233_company_images failed: delete allowed';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  SELECT count(*) INTO v_n FROM hr.company_signatures WHERE id = v_sig AND NOT is_active;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't233_company_images failed: the deactivated signature is gone';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't233_company_images failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't233_company_images failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t233_company_images
