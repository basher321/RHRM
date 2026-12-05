-- t241_pds_entry: migration 046 (spec 47). An address change keeps the address parts;
-- set_pds_secret stores a spouse NID encrypted (only the last 4 in clear), refuses a bad
-- NID, an unknown kind and a missing key.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't241_pds_entry';

DO $$
DECLARE
  v_sa    uuid;
  v_off   uuid;
  v_dist  uuid;
  v_emp   uuid;
  v_sp    uuid;
  v_last4 text;
  v_n     integer;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id, geo_district_id INTO v_off, v_dist FROM hr.offices WHERE office_level = 'head_office' AND is_active LIMIT 1;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender, joining_date,
                            appointed_office_id)
  VALUES ('T241-001', '0001', DATE '1985-01-01', 'ssc', 'male', DATE '2010-01-01', v_off)
  RETURNING id INTO v_emp;
  INSERT INTO hr.employee_addresses (employee_id, address_kind, line_en, geo_district_id, effective_from)
  VALUES (v_emp, 'permanent', 'Old line', v_dist, DATE '2010-01-01');

  PERFORM hr.change_employee_address(v_emp, 'permanent', DATE '2020-01-01',
    '{"village": "Test Village", "house_no": "12", "road_block": "Road 3", "union_ward": "Ward 2"}'::jsonb);
  SELECT count(*) INTO v_n FROM hr.employee_addresses
   WHERE employee_id = v_emp AND effective_to IS NULL AND village = 'Test Village' AND house_no = '12'
     AND road_block = 'Road 3' AND union_ward = 'Ward 2' AND line_en = 'Old line' AND geo_district_id = v_dist;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't241_pds_entry failed: address parts not kept by the change';
  END IF;

  INSERT INTO hr.employee_spouses (employee_id, name_en) VALUES (v_emp, 'T241 Spouse') RETURNING id INTO v_sp;
  PERFORM set_config('app.enc_key', 't241-test-key-not-a-secret', true);
  v_last4 := hr.set_pds_secret('spouse_nid', v_sp, '1234567890');
  IF v_last4 <> '7890' THEN
    RAISE EXCEPTION 't241_pds_entry failed: last 4 is %', v_last4;
  END IF;
  SELECT count(*) INTO v_n FROM hr.employee_spouses
   WHERE id = v_sp AND nid_last4 = '7890' AND nid_enc IS NOT NULL
     AND position('1234567890' IN encode(nid_enc, 'escape')) = 0;
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't241_pds_entry failed: NID not stored encrypted';
  END IF;

  BEGIN
    PERFORM hr.set_pds_secret('spouse_nid', v_sp, '12345');
    RAISE EXCEPTION 't241_pds_entry failed: 5-digit NID accepted';
  EXCEPTION WHEN check_violation THEN NULL;
  END;
  BEGIN
    PERFORM hr.set_pds_secret('passport', v_sp, '12345678');
    RAISE EXCEPTION 't241_pds_entry failed: unknown kind accepted';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
  PERFORM set_config('app.enc_key', '', true);
  BEGIN
    PERFORM hr.set_pds_secret('spouse_nid', v_sp, '1234567890');
    RAISE EXCEPTION 't241_pds_entry failed: stored without a key';
  EXCEPTION WHEN invalid_parameter_value THEN NULL;
  END;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't241_pds_entry failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't241_pds_entry failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t241_pds_entry
