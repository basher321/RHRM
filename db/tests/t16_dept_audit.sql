-- t16_dept_audit: a department inserts under Head Office; a department cycle fails
-- (check_violation 23514 containing 'cycle'); an UPDATE on hr.offices writes one
-- audit.log row with the session's user_id; DELETE on hr.offices by rakub_app fails
-- with permission denied (42501).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000016';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't16_dept_audit';

DO $$
DECLARE
  c_user   constant uuid := '00000000-0000-4000-8000-000000000016';
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_dept_a uuid;
  v_dept_b uuid;
  v_count  int;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  IF v_dist IS NULL THEN
    RAISE EXCEPTION 't16_dept_audit failed: no districts found (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T16-HO', 'T16 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;

  -- Departments under Head Office: A, then B under A.
  INSERT INTO hr.departments (dept_code, name_en, office_id)
  VALUES ('T16-A', 'T16 Department A', v_ho) RETURNING id INTO v_dept_a;
  INSERT INTO hr.departments (dept_code, name_en, office_id, parent_department_id)
  VALUES ('T16-B', 'T16 Department B', v_ho, v_dept_a) RETURNING id INTO v_dept_b;

  -- Putting A under B would make A its own ancestor.
  v_state := NULL;
  BEGIN
    UPDATE hr.departments SET parent_department_id = v_dept_b WHERE id = v_dept_a;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't16_dept_audit failed: a department cycle was accepted';
  ELSIF v_state <> '23514' OR position('cycle' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't16_dept_audit failed: department cycle expected check_violation containing cycle, got %: %', v_state, v_msg;
  END IF;

  -- An office update writes exactly one audit row.
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T16-DV', 'T16 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;

  UPDATE hr.offices SET phone = '0000-T16' WHERE id = v_div;

  SELECT count(*) INTO v_count
    FROM audit.log
   WHERE table_name = 'hr.offices' AND row_id = v_div AND action = 'update';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't16_dept_audit failed: expected 1 audit row for the office update, found %', v_count;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM audit.log
                  WHERE table_name = 'hr.offices' AND row_id = v_div AND action = 'update'
                    AND user_id = c_user) THEN
    RAISE EXCEPTION 't16_dept_audit failed: the audit row does not carry the session user_id';
  END IF;

  -- rakub_app cannot delete offices.
  v_state := NULL;
  BEGIN
    DELETE FROM hr.offices WHERE id = v_div;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't16_dept_audit failed: DELETE on hr.offices succeeded';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't16_dept_audit failed: DELETE expected permission denied (42501), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't16_dept_audit failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't16_dept_audit failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t16_dept_audit
