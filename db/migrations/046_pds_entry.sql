-- 046_pds_entry.sql
-- Step 47: the PDS fields of step 46 can be entered on screens.
--   * hr.change_employee_address also takes the address parts village, house_no,
--     road_block and union_ward (the other fields carry over as before)
--   * hr.set_pds_secret(kind, id, value): stores a spouse / child NID or the cash security
--     account encrypted with app.enc_key (the counterpart of hr.reveal_pds_secret)
-- UTF-8 without a byte-order mark.

BEGIN;

CREATE OR REPLACE FUNCTION hr.change_employee_address(p_employee_id uuid, p_kind text, p_effective_from date,
                                                      p_row jsonb)
RETURNS uuid
LANGUAGE plpgsql VOLATILE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_allowed text[] := ARRAY['line_en', 'line_bn', 'post_office', 'post_code', 'geo_thana_id',
                            'thana_text', 'geo_district_id', 'village', 'house_no', 'road_block',
                            'union_ward'];
  v_key   text;
  v_cur   hr.employee_addresses%ROWTYPE;
  v_new   hr.employee_addresses%ROWTYPE;
  v_found boolean;
  v_id    uuid;
BEGIN
  IF p_effective_from IS NULL THEN
    RAISE EXCEPTION 'change_employee_address: effective_from is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_kind IS NULL OR p_kind NOT IN ('permanent', 'mailing', 'other') THEN
    RAISE EXCEPTION 'change_employee_address: kind must be permanent, mailing or other'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  FOR v_key IN SELECT jsonb_object_keys(coalesce(p_row, '{}'::jsonb)) LOOP
    IF NOT v_key = ANY (v_allowed) THEN
      RAISE EXCEPTION 'change_employee_address: field "%" cannot be set here', v_key
        USING ERRCODE = 'invalid_parameter_value';
    END IF;
  END LOOP;

  SELECT * INTO v_cur
    FROM hr.employee_addresses a
   WHERE a.employee_id = p_employee_id
     AND a.address_kind = p_kind
     AND a.effective_from <= p_effective_from
     AND (a.effective_to IS NULL OR p_effective_from < a.effective_to)
   FOR UPDATE;
  v_found := FOUND;

  IF v_found THEN
    IF p_effective_from <= v_cur.effective_from THEN
      RAISE EXCEPTION 'change_employee_address: the change must start after the current % address''s start (%)',
        p_kind, v_cur.effective_from
        USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF v_cur.effective_to IS NOT NULL THEN
      RAISE EXCEPTION 'change_employee_address: a later % address already starts on %', p_kind, v_cur.effective_to
        USING ERRCODE = 'invalid_parameter_value';
    END IF;
    v_new := v_cur;
  END IF;
  v_new := jsonb_populate_record(v_new, coalesce(p_row, '{}'::jsonb));

  IF v_found THEN
    UPDATE hr.employee_addresses SET effective_to = p_effective_from WHERE id = v_cur.id;
  END IF;

  INSERT INTO hr.employee_addresses
    (employee_id, address_kind, line_en, line_bn, post_office, post_code, geo_thana_id,
     thana_text, geo_district_id, village, house_no, road_block, union_ward, effective_from)
  VALUES
    (p_employee_id, p_kind, v_new.line_en, v_new.line_bn, v_new.post_office, v_new.post_code,
     v_new.geo_thana_id, v_new.thana_text, v_new.geo_district_id, v_new.village, v_new.house_no,
     v_new.road_block, v_new.union_ward, p_effective_from)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Runs as the caller (SECURITY INVOKER): row-level security decides which rows can be
-- changed; the value is only a bound parameter and is never stored in clear.
CREATE FUNCTION hr.set_pds_secret(p_kind text, p_id uuid, p_value text)
RETURNS char(4)
LANGUAGE plpgsql VOLATILE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_key   text := current_setting('app.enc_key', true);
  v_value text := nullif(btrim(p_value), '');
  v_last4 char(4);
BEGIN
  IF v_key IS NULL OR v_key = '' THEN
    RAISE EXCEPTION 'set_pds_secret: the encryption key is not set'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF v_value IS NULL OR length(v_value) < 4 THEN
    RAISE EXCEPTION 'set_pds_secret: the value must have at least 4 characters'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_kind IN ('spouse_nid', 'child_nid') AND v_value !~ '^([0-9]{10}|[0-9]{13}|[0-9]{17})$' THEN
    RAISE EXCEPTION 'An NID number has 10, 13 or 17 digits.'
      USING ERRCODE = 'check_violation';
  END IF;
  v_last4 := right(v_value, 4);
  IF p_kind = 'spouse_nid' THEN
    UPDATE hr.employee_spouses SET nid_enc = hr.pgp_sym_encrypt(v_value, v_key), nid_last4 = v_last4
     WHERE id = p_id;
  ELSIF p_kind = 'child_nid' THEN
    UPDATE hr.employee_children SET nid_enc = hr.pgp_sym_encrypt(v_value, v_key), nid_last4 = v_last4
     WHERE id = p_id;
  ELSIF p_kind = 'cash_security' THEN
    UPDATE hr.employee_pds_details
       SET cash_security_account_enc = hr.pgp_sym_encrypt(v_value, v_key),
           cash_security_account_last4 = v_last4
     WHERE id = p_id;
  ELSE
    RAISE EXCEPTION 'set_pds_secret: unknown kind %', p_kind USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'set_pds_secret: row not found' USING ERRCODE = 'no_data_found';
  END IF;
  RETURN v_last4;
END
$$;
REVOKE ALL ON FUNCTION hr.set_pds_secret(text, uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION hr.set_pds_secret(text, uuid, text) TO rakub_app;


COMMIT;
