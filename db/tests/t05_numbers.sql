-- t05_numbers: two calls of hr.next_number('office_order_no') return consecutive,
-- correctly padded values with prefix 'HRD-'; an unknown key raises an error naming it.
\set ON_ERROR_STOP 1
BEGIN;

DO $$
DECLARE
  v_first  text;
  v_second text;
  v_raised boolean := false;
  v_msg    text;
BEGIN
  v_first  := hr.next_number('office_order_no');
  v_second := hr.next_number('office_order_no');

  IF v_first !~ '^HRD-[0-9]{6}$' OR v_second !~ '^HRD-[0-9]{6}$' THEN
    RAISE EXCEPTION 't05_numbers failed: expected HRD- plus 6 digits, got % and %', v_first, v_second;
  END IF;
  IF substr(v_second, 5)::bigint <> substr(v_first, 5)::bigint + 1 THEN
    RAISE EXCEPTION 't05_numbers failed: % and % are not consecutive', v_first, v_second;
  END IF;

  BEGIN
    PERFORM hr.next_number('t05_no_such_key');
  EXCEPTION WHEN no_data_found THEN
    GET STACKED DIAGNOSTICS v_msg = MESSAGE_TEXT;
    v_raised := position('t05_no_such_key' IN v_msg) > 0;
  END;
  IF NOT v_raised THEN
    RAISE EXCEPTION 't05_numbers failed: unknown key did not raise an error naming the key';
  END IF;
END
$$;

ROLLBACK;
\echo OK t05_numbers
