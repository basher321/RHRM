-- t52_masters_seed: the 11 education boards and 14 exam levels exist; level ranks are
-- unique. Read-only; needs no session values.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
DECLARE
  c_boards constant text[] := ARRAY['dhaka', 'rajshahi', 'cumilla', 'jashore', 'chattogram',
                                    'barishal', 'sylhet', 'dinajpur', 'mymensingh',
                                    'madrasah', 'technical'];
  c_levels constant text[] := ARRAY['jsc', 'ssc', 'dakhil', 'o_level', 'hsc', 'alim', 'a_level',
                                    'diploma', 'bachelor_pass', 'bachelor_hons', 'masters',
                                    'mphil', 'phd', 'other'];
  v_missing text;
  v_count   int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT string_agg(code, ', ') INTO v_missing
    FROM unnest(c_boards) AS code
   WHERE NOT EXISTS (SELECT 1 FROM hr.education_boards b WHERE b.board_code = code);
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 't52_masters_seed failed: missing education board(s): % (run migrate.ps1 -Seed)', v_missing;
  END IF;

  SELECT string_agg(code, ', ') INTO v_missing
    FROM unnest(c_levels) AS code
   WHERE NOT EXISTS (SELECT 1 FROM hr.exam_levels l WHERE l.level_code = code);
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 't52_masters_seed failed: missing exam level(s): % (run migrate.ps1 -Seed)', v_missing;
  END IF;

  SELECT count(*) - count(DISTINCT level_rank) INTO v_count FROM hr.exam_levels;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't52_masters_seed failed: level_rank is not unique (% duplicate(s))', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't52_masters_seed failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't52_masters_seed failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t52_masters_seed
