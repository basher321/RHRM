-- t18_grade_steps: in nps_2015, for grades 6 to 20 the last step equals max_basic
-- exactly; grade 9 step 2 = 2310000 poisha; grade 1 has 1 step; steps rise strictly in
-- every grade; calling hr.generate_grade_steps again fails with unique_violation (23505)
-- and adds no rows.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000018';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't18_grade_steps';

DO $$
DECLARE
  v_scale  uuid;
  v_grade9 uuid;
  v_count  int;
  v_before int;
  v_basic  bigint;
  r        record;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT id INTO v_scale FROM hr.pay_scales WHERE scale_code = 'nps_2015';
  IF v_scale IS NULL THEN
    RAISE EXCEPTION 't18_grade_steps failed: pay scale nps_2015 not found (run migrate.ps1 -Seed)';
  END IF;

  -- Grades 6-20: last step = max basic.
  FOR r IN
    SELECT g.grade_no, g.max_basic_poisha,
           (SELECT st.basic_poisha FROM hr.pay_grade_steps st
             WHERE st.pay_grade_id = g.id ORDER BY st.step_no DESC LIMIT 1) AS last_basic
      FROM hr.pay_grades g
     WHERE g.pay_scale_id = v_scale AND g.grade_no BETWEEN 6 AND 20
     ORDER BY g.grade_no
  LOOP
    IF r.last_basic IS DISTINCT FROM r.max_basic_poisha THEN
      RAISE EXCEPTION 't18_grade_steps failed: grade % last step is %, expected max basic %',
        r.grade_no, r.last_basic, r.max_basic_poisha;
    END IF;
  END LOOP;

  -- Grade 9 step 2.
  SELECT id INTO v_grade9 FROM hr.pay_grades WHERE pay_scale_id = v_scale AND grade_no = 9;
  SELECT basic_poisha INTO v_basic
    FROM hr.pay_grade_steps WHERE pay_grade_id = v_grade9 AND step_no = 2;
  IF v_basic IS DISTINCT FROM 2310000 THEN
    RAISE EXCEPTION 't18_grade_steps failed: grade 9 step 2 is % poisha, expected 2310000', v_basic;
  END IF;

  -- Grade 1: exactly one step.
  SELECT count(*) INTO v_count
    FROM hr.pay_grade_steps st
    JOIN hr.pay_grades g ON g.id = st.pay_grade_id
   WHERE g.pay_scale_id = v_scale AND g.grade_no = 1;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't18_grade_steps failed: grade 1 has % steps, expected 1', v_count;
  END IF;

  -- In every grade, each step is higher than the step before it.
  SELECT count(*) INTO v_count
    FROM (SELECT st.basic_poisha,
                 lag(st.basic_poisha) OVER (PARTITION BY st.pay_grade_id ORDER BY st.step_no) AS prev_basic
            FROM hr.pay_grade_steps st) x
   WHERE x.basic_poisha <= x.prev_basic;
  IF v_count > 0 THEN
    RAISE EXCEPTION 't18_grade_steps failed: % step(s) are not higher than the step before', v_count;
  END IF;

  -- Generating again: exactly unique_violation with 'already has steps', and no new rows.
  SELECT count(*) INTO v_before FROM hr.pay_grade_steps WHERE pay_grade_id = v_grade9;
  v_state := NULL;
  BEGIN
    PERFORM hr.generate_grade_steps(v_grade9);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't18_grade_steps failed: generate_grade_steps ran again on grade 9 without error';
  ELSIF v_state <> '23505' OR position('already has steps' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't18_grade_steps failed: second generate_grade_steps expected 23505 ''already has steps'', got %: %', v_state, v_msg;
  END IF;
  SELECT count(*) INTO v_count FROM hr.pay_grade_steps WHERE pay_grade_id = v_grade9;
  IF v_count <> v_before THEN
    RAISE EXCEPTION 't18_grade_steps failed: grade 9 step count changed from % to %', v_before, v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't18_grade_steps failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't18_grade_steps failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t18_grade_steps
