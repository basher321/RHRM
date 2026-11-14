-- t23_leave_types: casual has annual_quota_days 20; a per_duty_days type without a
-- divisor fails with check_violation (23514); a second active PRL type fails with
-- unique_violation (23505).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000023';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't23_leave_types';

DO $$
DECLARE
  v_quota smallint;
  v_state text;
  v_msg   text;
BEGIN
  SELECT annual_quota_days INTO v_quota FROM hr.leave_types WHERE leave_code = 'casual';
  IF NOT FOUND THEN
    RAISE EXCEPTION 't23_leave_types failed: leave type casual not found (run migrate.ps1 -Seed)';
  END IF;
  IF v_quota IS DISTINCT FROM 20 THEN
    RAISE EXCEPTION 't23_leave_types failed: casual annual_quota_days is %, expected 20', v_quota;
  END IF;

  -- per_duty_days without a divisor.
  v_state := NULL;
  BEGIN
    INSERT INTO hr.leave_types (leave_code, name_en, pay_rule, accrual_rule)
    VALUES ('t23_no_divisor', 'T23 No Divisor', 'full', 'per_duty_days');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't23_leave_types failed: a per_duty_days leave type without a divisor was inserted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't23_leave_types failed: missing divisor expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- A second active PRL type (the seeded 'prl' row is the first).
  IF NOT EXISTS (SELECT 1 FROM hr.leave_types WHERE is_prl AND is_active) THEN
    RAISE EXCEPTION 't23_leave_types failed: no active PRL leave type found (run migrate.ps1 -Seed)';
  END IF;
  v_state := NULL;
  BEGIN
    INSERT INTO hr.leave_types (leave_code, name_en, pay_rule, accrual_rule, is_prl)
    VALUES ('t23_prl_two', 'T23 Second PRL', 'full', 'none', true);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't23_leave_types failed: a second active PRL leave type was inserted';
  ELSIF v_state <> '23505' THEN
    RAISE EXCEPTION 't23_leave_types failed: second PRL expected unique_violation (23505), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't23_leave_types failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't23_leave_types failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t23_leave_types
