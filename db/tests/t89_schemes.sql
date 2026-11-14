-- t89_schemes: exactly the 7 nominee schemes exist, and pf, pension and gratuity are
-- the ones required for active staff.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't89_schemes';

DO $$
DECLARE
  v_sa       uuid;
  v_codes    text[];
  v_required text[];
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't89_schemes failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT array_agg(scheme_code ORDER BY scheme_code) INTO v_codes FROM hr.nominee_schemes;
  IF v_codes IS DISTINCT FROM ARRAY['death_donation', 'gratuity', 'leave_encashment', 'other',
                                    'pension', 'pf', 'welfare_fund'] THEN
    RAISE EXCEPTION 't89_schemes failed: schemes are %, expected the 7 seeded schemes', v_codes;
  END IF;

  SELECT array_agg(scheme_code ORDER BY scheme_code) INTO v_required
    FROM hr.nominee_schemes WHERE required_for_active;
  IF v_required IS DISTINCT FROM ARRAY['gratuity', 'pension', 'pf'] THEN
    RAISE EXCEPTION 't89_schemes failed: required_for_active schemes are %, expected gratuity, pension, pf', v_required;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't89_schemes failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't89_schemes failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t89_schemes
