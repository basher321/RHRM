-- t179_formula_check: a valid formula saves on a component version and its dependencies
-- are recorded (component codes only; BASIC is the variable, not the component); formulas
-- containing a quote, a semicolon, the word SELECT, an unknown name or '--' each fail on
-- save with 22023 'invalid formula: <token>'; an unbalanced formula fails validation with
-- 22023 'invalid formula:'; a dependency cycle between two components fails with 23514
-- 'dependency cycle'; a dependency on a component whose processing_order is not lower
-- fails with 23514 'processing_order is not lower'.
-- Needs the seed db/seed/021_payroll.sql (variables BASIC, PF_RATE_BPS; component
-- MEDICAL_ALLOW at processing_order 20).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't179_formula_check';

DO $$
DECLARE
  v_sa      uuid;
  v_ok      uuid;
  v_bad     uuid;
  v_a       uuid;
  v_b       uuid;
  v_c       uuid;
  v_ids     text[];
  v_count   integer;
  v_formula text;
  v_token   text;
  i         integer;
  v_formulas text[] := ARRAY['BASIC * 2''', 'BASIC; SELECT 1', 'SELECT BASIC', 'BASIC * NOPE_X', '1 -- 2'];
  v_tokens   text[] := ARRAY['''',          ';',               'SELECT',       'NOPE_X',         '--'];
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't179_formula_check failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  IF NOT EXISTS (SELECT 1 FROM hr.formula_variables WHERE variable_code = 'BASIC')
     OR NOT EXISTS (SELECT 1 FROM hr.pay_components WHERE component_code = 'MEDICAL_ALLOW') THEN
    RAISE EXCEPTION 't179_formula_check failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  -- validate_formula returns the referenced identifiers.
  v_ids := hr.validate_formula('ROUND(BASIC * 45 / 100, 100)');
  IF v_ids IS DISTINCT FROM ARRAY['BASIC'] THEN
    RAISE EXCEPTION 't179_formula_check failed: validate_formula returned %, expected {BASIC}', v_ids;
  END IF;

  -- A valid formula saves; its dependency on MEDICAL_ALLOW is recorded, BASIC is not.
  INSERT INTO hr.pay_components (component_code, name_en, component_kind)
  VALUES ('T179_OK', 'T179 Valid', 'earning') RETURNING id INTO v_ok;
  INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, formula, processing_order)
  VALUES (v_ok, '2026-01-01', 'formula', 'ROUND(BASIC * PF_RATE_BPS / 10000, 1) + MEDICAL_ALLOW', 60);
  SELECT count(*) INTO v_count FROM hr.pay_component_dependencies
   WHERE component_id = v_ok AND depends_on_code = 'MEDICAL_ALLOW';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't179_formula_check failed: % dependency rows on MEDICAL_ALLOW, expected 1', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pay_component_dependencies WHERE component_id = v_ok;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't179_formula_check failed: % dependency rows for T179_OK, expected 1 (BASIC is a variable)', v_count;
  END IF;

  -- Invalid formulas fail on save with the offending token.
  INSERT INTO hr.pay_components (component_code, name_en, component_kind)
  VALUES ('T179_BAD', 'T179 Invalid', 'earning') RETURNING id INTO v_bad;
  FOR i IN 1 .. array_length(v_formulas, 1) LOOP
    v_formula := v_formulas[i];
    v_token   := v_tokens[i];
    v_state := NULL;
    BEGIN
      INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, formula, processing_order)
      VALUES (v_bad, '2026-01-01', 'formula', v_formula, 60);
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
    END;
    IF v_state IS NULL THEN
      RAISE EXCEPTION 't179_formula_check failed: formula [%] was saved', v_formula;
    ELSIF v_state <> '22023' OR v_msg NOT LIKE 'invalid formula: ' || v_token || '%' THEN
      RAISE EXCEPTION 't179_formula_check failed: formula [%] expected 22023 "invalid formula: %", got %: %',
        v_formula, v_token, v_state, v_msg;
    END IF;
  END LOOP;

  -- Unbalanced parentheses.
  v_state := NULL;
  BEGIN
    PERFORM hr.validate_formula('(BASIC + 1');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't179_formula_check failed: an unbalanced formula was accepted';
  ELSIF v_state <> '22023' OR v_msg NOT LIKE 'invalid formula:%' THEN
    RAISE EXCEPTION 't179_formula_check failed: unbalanced formula expected 22023 "invalid formula:", got %: %',
      v_state, v_msg;
  END IF;

  -- Dependency cycle: A (order 30) uses B (order 20); a new B version using A fails.
  INSERT INTO hr.pay_components (component_code, name_en, component_kind)
  VALUES ('T179_B', 'T179 B', 'earning') RETURNING id INTO v_b;
  INSERT INTO hr.pay_component_versions (component_id, effective_from, effective_to, calc_type, fixed_poisha, processing_order)
  VALUES (v_b, '2020-01-01', '2026-01-01', 'fixed', 100, 20);
  INSERT INTO hr.pay_components (component_code, name_en, component_kind)
  VALUES ('T179_A', 'T179 A', 'earning') RETURNING id INTO v_a;
  INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, formula, processing_order)
  VALUES (v_a, '2020-01-01', 'formula', 'T179_B * 2', 30);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, formula, processing_order)
    VALUES (v_b, '2026-01-01', 'formula', 'T179_A + 1', 40);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't179_formula_check failed: a dependency cycle T179_A <-> T179_B was saved';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%dependency cycle%' THEN
    RAISE EXCEPTION 't179_formula_check failed: cycle expected 23514 "dependency cycle", got %: %', v_state, v_msg;
  END IF;

  -- A dependency whose processing_order is not lower (C at 25 uses A at 30).
  INSERT INTO hr.pay_components (component_code, name_en, component_kind)
  VALUES ('T179_C', 'T179 C', 'earning') RETURNING id INTO v_c;
  v_state := NULL;
  BEGIN
    INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, formula, processing_order)
    VALUES (v_c, '2026-01-01', 'formula', 'T179_A + 1', 25);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't179_formula_check failed: a dependency on a later-processed component was saved';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%processing_order is not lower%' THEN
    RAISE EXCEPTION 't179_formula_check failed: order check expected 23514 "processing_order is not lower", got %: %',
      v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't179_formula_check failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't179_formula_check failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t179_formula_check
