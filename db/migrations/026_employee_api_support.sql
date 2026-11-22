-- 026_employee_api_support.sql
-- specs/33 Contract A: the field-rule map for a resource, and dated name and address
-- changes that close the current row and add the new one in one call.
-- Run as rakub_owner by db/tools/migrate.ps1.
--
-- Dates: history rows use daterange(effective_from, effective_to, '[)') (CLAUDE.md), so
-- a row closed with effective_to = D has D - 1 as its last day. The spec's wording
-- "effective_to = p_effective_from - 1" describes that last day; the stored value is
-- p_effective_from, the same as every closing in migrations 008-010.

BEGIN;

-- Field rules for the current user ----------------------------------------------------
-- One row per field that has a rule for any of the user's current roles. access is
-- hr.field_access for that field (most open over the roles, a role without a rule
-- counting by its grid permission); is_required is true if any of those roles has an
-- 'edit' rule that requires the field.

CREATE FUNCTION hr.field_access_map(p_resource_code text)
RETURNS TABLE (field_name text, access text, is_required boolean)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  WITH mine AS (
    SELECT fr.field_name, fr.access, fr.is_required
      FROM hr.field_rules fr
      JOIN hr.resources res ON res.id = fr.resource_id AND res.resource_code = p_resource_code
      JOIN hr.user_roles ur ON ur.role_id = fr.role_id
      JOIN hr.roles r       ON r.id = ur.role_id AND r.is_active
     WHERE ur.user_id = hr.current_user_id()
       AND ur.valid_from <= current_date
       AND (ur.valid_to IS NULL OR ur.valid_to >= current_date)
  )
  SELECT m.field_name,
         hr.field_access(p_resource_code, m.field_name),
         bool_or(m.access = 'edit' AND m.is_required)
    FROM mine m
   GROUP BY m.field_name
   ORDER BY m.field_name
$$;

-- Dated name change -------------------------------------------------------------------
-- The new row starts from the current one (fields not sent are carried over, except
-- change_reason) and p_row overrides fields; keys outside the name columns are refused.

CREATE FUNCTION hr.change_employee_name(p_employee_id uuid, p_effective_from date, p_row jsonb)
RETURNS uuid
LANGUAGE plpgsql VOLATILE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_allowed text[] := ARRAY['name_en', 'name_bn', 'first_name_en', 'middle_name_en', 'last_name_en',
                            'father_name_en', 'father_name_bn', 'mother_name_en', 'mother_name_bn',
                            'spouse_name_en', 'spouse_name_bn', 'change_reason'];
  v_key text;
  v_cur hr.employee_names%ROWTYPE;
  v_new hr.employee_names%ROWTYPE;
  v_id  uuid;
BEGIN
  IF p_effective_from IS NULL THEN
    RAISE EXCEPTION 'change_employee_name: effective_from is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  FOR v_key IN SELECT jsonb_object_keys(coalesce(p_row, '{}'::jsonb)) LOOP
    IF NOT v_key = ANY (v_allowed) THEN
      RAISE EXCEPTION 'change_employee_name: field "%" cannot be set here', v_key
        USING ERRCODE = 'invalid_parameter_value';
    END IF;
  END LOOP;

  SELECT * INTO v_cur
    FROM hr.employee_names n
   WHERE n.employee_id = p_employee_id
     AND n.effective_from <= p_effective_from
     AND (n.effective_to IS NULL OR p_effective_from < n.effective_to)
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'change_employee_name: employee % has no name valid on % (or is not visible)',
      p_employee_id, p_effective_from
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_effective_from <= v_cur.effective_from THEN
    RAISE EXCEPTION 'change_employee_name: the change must start after the current name''s start (%)',
      v_cur.effective_from
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF v_cur.effective_to IS NOT NULL THEN
    RAISE EXCEPTION 'change_employee_name: a later name already starts on %', v_cur.effective_to
      USING ERRCODE = 'invalid_parameter_value';
  END IF;

  v_new := v_cur;
  v_new.change_reason := NULL;
  v_new := jsonb_populate_record(v_new, coalesce(p_row, '{}'::jsonb));

  -- '[)': the old row's last day is p_effective_from - 1.
  UPDATE hr.employee_names SET effective_to = p_effective_from WHERE id = v_cur.id;

  INSERT INTO hr.employee_names
    (employee_id, name_en, name_bn, first_name_en, middle_name_en, last_name_en,
     father_name_en, father_name_bn, mother_name_en, mother_name_bn,
     spouse_name_en, spouse_name_bn, change_reason, effective_from)
  VALUES
    (p_employee_id, v_new.name_en, v_new.name_bn, v_new.first_name_en, v_new.middle_name_en,
     v_new.last_name_en, v_new.father_name_en, v_new.father_name_bn, v_new.mother_name_en,
     v_new.mother_name_bn, v_new.spouse_name_en, v_new.spouse_name_bn, v_new.change_reason,
     p_effective_from)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Dated address change ----------------------------------------------------------------
-- Same rules per address kind. When the employee has no address of that kind valid on
-- p_effective_from, the new row is simply added (overlaps are refused by the EXCLUDE
-- constraint).

CREATE FUNCTION hr.change_employee_address(p_employee_id uuid, p_kind text, p_effective_from date,
                                           p_row jsonb)
RETURNS uuid
LANGUAGE plpgsql VOLATILE SECURITY INVOKER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_allowed text[] := ARRAY['line_en', 'line_bn', 'post_office', 'post_code', 'geo_thana_id',
                            'thana_text', 'geo_district_id'];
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
     thana_text, geo_district_id, effective_from)
  VALUES
    (p_employee_id, p_kind, v_new.line_en, v_new.line_bn, v_new.post_office, v_new.post_code,
     v_new.geo_thana_id, v_new.thana_text, v_new.geo_district_id, p_effective_from)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Grants ------------------------------------------------------------------------------

GRANT EXECUTE ON FUNCTION hr.field_access_map(text)                          TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.change_employee_name(uuid, date, jsonb)         TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.change_employee_address(uuid, text, date, jsonb) TO rakub_app;

SELECT hr.assert_rls_conventions();

COMMIT;
