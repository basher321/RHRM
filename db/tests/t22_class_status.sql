-- t22_class_status: the 9 employee classes and 12 employment statuses exist; every
-- status has a kind; a status with kind 'gone' fails with check_violation (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000022';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't22_class_status';

DO $$
DECLARE
  c_classes  constant text[] := ARRAY['permanent', 'temporary', 'outsourcing', 'daily_basis',
                                      'contractual', 'deputation', 'attachment', 'ad_hoc', 'other'];
  c_statuses constant text[] := ARRAY['employed', 'prl', 'suspended', 'provisional_terminated',
                                      'resigned', 'retired', 'self_retired', 'terminated',
                                      'force_terminated', 'dismissed', 'deceased', 'cmm'];
  v_missing text;
  v_bad     text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT string_agg(code, ', ') INTO v_missing
    FROM unnest(c_classes) AS code
   WHERE NOT EXISTS (SELECT 1 FROM hr.employee_classes c WHERE c.class_code = code);
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 't22_class_status failed: missing employee class(es): % (run migrate.ps1 -Seed)', v_missing;
  END IF;

  SELECT string_agg(code, ', ') INTO v_missing
    FROM unnest(c_statuses) AS code
   WHERE NOT EXISTS (SELECT 1 FROM hr.employment_statuses s WHERE s.status_code = code);
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 't22_class_status failed: missing employment status(es): % (run migrate.ps1 -Seed)', v_missing;
  END IF;

  SELECT string_agg(status_code, ', ') INTO v_bad
    FROM hr.employment_statuses
   WHERE status_kind IS NULL
      OR status_kind NOT IN ('active', 'prl', 'suspended', 'separated', 'other');
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 't22_class_status failed: status(es) without a valid kind: %', v_bad;
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.employment_statuses (status_code, name_en, status_kind, draws_salary)
    VALUES ('t22_gone', 'T22 Gone', 'gone', false);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't22_class_status failed: a status with kind gone was inserted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't22_class_status failed: kind gone expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't22_class_status failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't22_class_status failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t22_class_status
