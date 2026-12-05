-- t240_pds_fields: the PDS tables of migration 045 (spec 46). One details row per employee;
-- spouse gender / relation lists are checked; the old system's career rows can be added but
-- not changed or deleted; reveal_pds_secret refuses an unknown kind and needs the key.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't240_pds_fields';

DO $$
DECLARE
  v_sa    uuid;
  v_off   uuid;
  v_emp   uuid;
  v_rec   uuid;
  v_sp    uuid;
  v_n     integer;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_off FROM hr.offices WHERE office_level = 'head_office' AND is_active LIMIT 1;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender, joining_date,
                            appointed_office_id)
  VALUES ('T240-001', '0001', DATE '1985-01-01', 'ssc', 'male', DATE '2010-01-01', v_off)
  RETURNING id INTO v_emp;

  INSERT INTO hr.employee_pds_details (employee_id, birth_place, police_verification, present_basic_poisha)
  VALUES (v_emp, 'Testpur', 'yes', 5248000);
  BEGIN
    INSERT INTO hr.employee_pds_details (employee_id, birth_place) VALUES (v_emp, 'Again');
    RAISE EXCEPTION 't240_pds_fields failed: second details row accepted';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
  BEGIN
    UPDATE hr.employee_pds_details SET police_verification = 'maybe' WHERE employee_id = v_emp;
    RAISE EXCEPTION 't240_pds_fields failed: police_verification maybe accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;

  INSERT INTO hr.employee_spouses (employee_id, name_en, gender, relation)
  VALUES (v_emp, 'T240 Spouse', 'female', 'wife') RETURNING id INTO v_sp;
  BEGIN
    INSERT INTO hr.employee_spouses (employee_id, name_en, relation) VALUES (v_emp, 'X', 'cousin');
    RAISE EXCEPTION 't240_pds_fields failed: relation cousin accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  INSERT INTO hr.employee_children (employee_id, name_en, gender, is_disabled)
  VALUES (v_emp, 'T240 Child', 'male', false);

  INSERT INTO hr.legacy_career_records (employee_id, record_kind, from_text, to_text, legacy_table, legacy_id)
  VALUES (v_emp, 'transfer', 'A', 'B', 'transfer', 't240-1') RETURNING id INTO v_rec;
  BEGIN
    INSERT INTO hr.legacy_career_records (employee_id, record_kind, legacy_table, legacy_id)
    VALUES (v_emp, 'transfer', 'transfer', 't240-1');
    RAISE EXCEPTION 't240_pds_fields failed: same old row loaded twice';
  EXCEPTION WHEN unique_violation THEN NULL;
  END;
  BEGIN
    UPDATE hr.legacy_career_records SET to_text = 'C' WHERE id = v_rec;
    RAISE EXCEPTION 't240_pds_fields failed: old career row changed';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    DELETE FROM hr.legacy_career_records WHERE id = v_rec;
    RAISE EXCEPTION 't240_pds_fields failed: old career row deleted';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;

  BEGIN
    PERFORM hr.reveal_pds_secret('passport', v_sp);
    RAISE EXCEPTION 't240_pds_fields failed: unknown kind accepted';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
  PERFORM set_config('app.enc_key', '', true);
  BEGIN
    PERFORM hr.reveal_pds_secret('spouse_nid', v_sp);
    RAISE EXCEPTION 't240_pds_fields failed: reveal without a key';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;

  SELECT count(*) INTO v_n FROM hr.employee_addresses WHERE village IS NOT NULL AND employee_id = v_emp;
  IF v_n <> 0 THEN
    RAISE EXCEPTION 't240_pds_fields failed: unexpected address rows';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't240_pds_fields failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't240_pds_fields failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t240_pds_fields
