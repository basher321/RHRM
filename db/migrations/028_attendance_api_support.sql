-- 028_attendance_api_support.sql  (specs/36_api_attendance_leave.md, Contract A)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Device keys (hash only), self-punch for employees (mobile GPS / computer login) and
-- linking unmatched punches once their enrol ID is registered.

BEGIN;

-- Device keys ---------------------------------------------------------------------------

ALTER TABLE hr.attendance_devices
  ADD COLUMN api_key_hash   TEXT        NULL UNIQUE CHECK (api_key_hash ~ '^[0-9a-f]{64}$'),
  ADD COLUMN api_key_set_at timestamptz NULL;

-- The active device for a key hash (sha256 hex), or NULL; records last_sync_at.
CREATE FUNCTION hr.resolve_device_key(p_key_hash text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_id uuid;
BEGIN
  IF p_key_hash IS NULL OR p_key_hash !~ '^[0-9a-f]{64}$' THEN
    RETURN NULL;
  END IF;
  UPDATE hr.attendance_devices SET last_sync_at = now()
   WHERE api_key_hash = p_key_hash AND is_active
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Stores a new key hash for a device (the key itself is never stored).
CREATE FUNCTION hr.set_device_key(p_device_id uuid, p_key_hash text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_office uuid;
  v_found  boolean;
BEGIN
  IF NOT hr.has_permission('attendance', 'edit') THEN
    RAISE EXCEPTION 'Setting a device key needs edit on attendance'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_key_hash IS NULL OR p_key_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'set_device_key: the key hash must be 64 hex characters'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  SELECT true, office_id INTO v_found, v_office FROM hr.attendance_devices WHERE id = p_device_id FOR UPDATE;
  IF NOT coalesce(v_found, false) THEN
    RAISE EXCEPTION 'Device % does not exist', p_device_id USING ERRCODE = 'no_data_found';
  END IF;
  IF (v_office IS NULL AND NOT hr.has_all_offices())
     OR (v_office IS NOT NULL AND NOT hr.can_see_office(v_office)) THEN
    RAISE EXCEPTION 'Setting the key of device % needs its office in your scope', p_device_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  UPDATE hr.attendance_devices SET api_key_hash = p_key_hash, api_key_set_at = now() WHERE id = p_device_id;
END
$$;

-- Self-punch ----------------------------------------------------------------------------

-- An employee's own punch (mobile GPS or computer login), now. Needs a registered ID of
-- that kind valid today; the GPS radius rule is the one of hr.import_punches. At most one
-- self-punch per employee per minute. Records an import with source 'self_punch'.
CREATE FUNCTION hr.self_punch(p_kind text, p_lat_e6 integer, p_lon_e6 integer, p_accuracy_m integer)
RETURNS TABLE (punch_id bigint, is_valid boolean, invalid_reason text)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_emp    uuid := hr.current_employee_id();
  v_today  date := (now() AT TIME ZONE 'Asia/Dhaka')::date;
  v_enrol  text;
  v_olat   integer;
  v_olon   integer;
  v_reason text;
  v_import uuid := gen_random_uuid();
  v_id     bigint;
BEGIN
  IF p_kind IS NULL OR p_kind NOT IN ('mobile_gps', 'computer_login') THEN
    RAISE EXCEPTION 'A self-punch is mobile_gps or computer_login (got %)', p_kind
      USING ERRCODE = 'check_violation';
  END IF;
  IF v_emp IS NULL THEN
    RAISE EXCEPTION 'Your user is not linked to an employee record'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT d.enrol_id INTO v_enrol
    FROM hr.employee_device_ids d
   WHERE d.employee_id = v_emp AND d.device_kind = p_kind
     AND d.valid_from <= v_today AND (d.valid_to IS NULL OR v_today <= d.valid_to)
   ORDER BY d.valid_from DESC LIMIT 1;
  IF v_enrol IS NULL THEN
    RAISE EXCEPTION 'No % ID is registered for you today; ask HR to register one', p_kind
      USING ERRCODE = 'check_violation';
  END IF;
  PERFORM 1 FROM hr.employees WHERE id = v_emp FOR UPDATE;
  IF EXISTS (SELECT 1 FROM hr.attendance_punches ap
              WHERE ap.employee_id = v_emp AND ap.device_kind = p_kind
                AND ap.punched_at > now() - interval '1 minute') THEN
    RAISE EXCEPTION 'You punched less than a minute ago'
      USING ERRCODE = 'check_violation';
  END IF;

  IF p_kind = 'mobile_gps' THEN
    SELECT o.latitude_e6, o.longitude_e6 INTO v_olat, v_olon
      FROM hr.employee_postings p JOIN hr.offices o ON o.id = p.office_id
     WHERE p.employee_id = v_emp AND p.effective_from <= v_today
       AND (p.effective_to IS NULL OR v_today < p.effective_to);
    v_reason := CASE
      WHEN v_olat IS NULL OR v_olon IS NULL THEN 'no office location'
      WHEN p_lat_e6 IS NULL OR p_lon_e6 IS NULL
           OR hr.distance_m(p_lat_e6, p_lon_e6, v_olat, v_olon) > hr.param('gps_radius_m', v_today)::integer
        THEN 'outside office radius'
    END;
  END IF;

  INSERT INTO hr.attendance_imports (id, source, file_name, rows_total, rows_inserted, rows_duplicate,
                                     rows_unmatched, rows_invalid, imported_by)
  VALUES (v_import, 'self_punch', NULL, 1, 1, 0, 0, 0, hr.current_user_id());
  INSERT INTO hr.attendance_punches (import_id, device_kind, enrol_id, employee_id, punched_at,
                                     latitude_e6, longitude_e6, accuracy_m, is_valid, invalid_reason)
  VALUES (v_import, p_kind, v_enrol, v_emp, now(), p_lat_e6, p_lon_e6, p_accuracy_m,
          v_reason IS NULL, v_reason)
  RETURNING id INTO v_id;

  punch_id := v_id;
  is_valid := v_reason IS NULL;
  invalid_reason := v_reason;
  RETURN NEXT;
END
$$;

-- Linking unmatched punches -------------------------------------------------------------

-- Fills employee_id (only) on punches of this kind and enrol ID that have none, using the
-- ID registration valid on each punch's date. One audit.log row per call with the count.
CREATE FUNCTION hr.link_unmatched_punches(p_device_kind text, p_enrol_id text) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_count integer;
BEGIN
  IF NOT hr.has_permission('attendance', 'edit') THEN
    RAISE EXCEPTION 'Linking punches needs edit on attendance'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  UPDATE hr.attendance_punches ap
     SET employee_id = ed.employee_id
    FROM hr.employee_device_ids ed
   WHERE ap.employee_id IS NULL
     AND ap.device_kind = p_device_kind AND ap.enrol_id = p_enrol_id
     AND ed.device_kind = ap.device_kind AND ed.enrol_id = ap.enrol_id
     AND ed.valid_from <= (ap.punched_at AT TIME ZONE 'Asia/Dhaka')::date
     AND (ed.valid_to IS NULL OR (ap.punched_at AT TIME ZONE 'Asia/Dhaka')::date <= ed.valid_to);
  GET DIAGNOSTICS v_count = ROW_COUNT;
  INSERT INTO audit.log (user_id, client_ip, request_id, table_name, action, new_data)
  VALUES (hr.current_user_id(), current_setting('app.client_ip', true), current_setting('app.request_id', true),
          'hr.attendance_punches', 'update',
          jsonb_build_object('linked', v_count, 'device_kind', p_device_kind, 'enrol_id', p_enrol_id));
  RETURN v_count;
END
$$;

-- Grants ------------------------------------------------------------------------------

REVOKE ALL ON FUNCTION hr.resolve_device_key(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.set_device_key(uuid, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.self_punch(text, integer, integer, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION hr.link_unmatched_punches(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION hr.resolve_device_key(text)                     TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.set_device_key(uuid, text)                   TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.self_punch(text, integer, integer, integer)  TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.link_unmatched_punches(text, text)           TO rakub_app;

SELECT hr.assert_rls_conventions();

COMMIT;
