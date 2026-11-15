-- t180_formula_eval: hr.eval_formula evaluates in NUMERIC:
--   ROUND(BASIC * 45 / 100, 100) with BASIC 5441000           = 2448500
--   IF(BASIC > 5000000, 1, 2) with BASIC 5441000 / 100         = 1 / 2
--   MIN(BASIC, 300) / MAX(BASIC, 300) with BASIC 500           = 300 / 500
--   IF(IS_FEMALE = 1 AND BASIC >= 100, MAX(BASIC, 1000), MIN(BASIC, 50)) with
--      IS_FEMALE 1, BASIC 200                                  = 1000
--   FLOOR(BASIC / 3, 1) / CEIL(BASIC / 3, 1) / ROUND(BASIC / 3) with BASIC 1000
--                                                              = 333 / 334 / 333
--   FLOOR(BASIC, 100) / CEIL(BASIC, 100) with BASIC 2448450    = 2448400 / 2448500
-- BASIC / (PAID_DAYS - PAID_DAYS) fails with 22012 'division by zero in formula' and the
-- message names the formula.
-- Needs the seed db/seed/021_payroll.sql (variables BASIC, IS_FEMALE, PAID_DAYS).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't180_formula_eval';

DO $$
DECLARE
  v_sa    uuid;
  v_got   numeric;
  r       record;
  v_state text;
  v_msg   text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't180_formula_eval failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  IF NOT EXISTS (SELECT 1 FROM hr.formula_variables WHERE variable_code = 'PAID_DAYS') THEN
    RAISE EXCEPTION 't180_formula_eval failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  FOR r IN SELECT * FROM (VALUES
      ('ROUND(BASIC * 45 / 100, 100)',                                    '{"BASIC": 5441000}'::jsonb,              2448500::numeric),
      ('IF(BASIC > 5000000, 1, 2)',                                       '{"BASIC": 5441000}'::jsonb,              1),
      ('IF(BASIC > 5000000, 1, 2)',                                       '{"BASIC": 100}'::jsonb,                  2),
      ('MIN(BASIC, 300)',                                                 '{"BASIC": 500}'::jsonb,                  300),
      ('MAX(BASIC, 300)',                                                 '{"BASIC": 500}'::jsonb,                  500),
      ('IF(IS_FEMALE = 1 AND BASIC >= 100, MAX(BASIC, 1000), MIN(BASIC, 50))', '{"IS_FEMALE": 1, "BASIC": 200}'::jsonb, 1000),
      ('FLOOR(BASIC / 3, 1)',                                             '{"BASIC": 1000}'::jsonb,                 333),
      ('CEIL(BASIC / 3, 1)',                                              '{"BASIC": 1000}'::jsonb,                 334),
      ('ROUND(BASIC / 3)',                                                '{"BASIC": 1000}'::jsonb,                 333),
      ('FLOOR(BASIC, 100)',                                               '{"BASIC": 2448450}'::jsonb,              2448400),
      ('CEIL(BASIC, 100)',                                                '{"BASIC": 2448450}'::jsonb,              2448500)
    ) AS t (formula, vals, expected)
  LOOP
    v_got := hr.eval_formula(r.formula, r.vals);
    IF v_got IS DISTINCT FROM r.expected THEN
      RAISE EXCEPTION 't180_formula_eval failed: eval_formula(%, %) = %, expected %', r.formula, r.vals, v_got, r.expected;
    END IF;
  END LOOP;

  -- Division by zero gives a clear error naming the formula.
  v_state := NULL;
  BEGIN
    v_got := hr.eval_formula('BASIC / (PAID_DAYS - PAID_DAYS)', '{"BASIC": 100, "PAID_DAYS": 30}'::jsonb);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't180_formula_eval failed: division by zero returned %', v_got;
  ELSIF v_state <> '22012' OR v_msg NOT LIKE 'division by zero in formula%'
        OR position('BASIC / (PAID_DAYS - PAID_DAYS)' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't180_formula_eval failed: expected 22012 "division by zero in formula" naming the formula, got %: %',
      v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't180_formula_eval failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't180_formula_eval failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t180_formula_eval
