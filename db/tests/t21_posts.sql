-- t21_posts: the seeded posts have valid office levels; inserting a post with level
-- 'region' fails with check_violation (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.user_id    = '00000000-0000-4000-8000-000000000021';
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't21_posts';

DO $$
DECLARE
  c_posts  constant text[] := ARRAY['divisional_gm', 'dao', 'zm', 'zao', 'manager',
                                    'second_officer', 'head_of_department', 'field_officer',
                                    'cashier', 'desk_officer', 'other'];
  c_levels constant text[] := ARRAY['head_office', 'division', 'zone', 'branch', 'div_audit',
                                    'zone_audit', 'training_institute', 'other'];
  v_missing text;
  v_bad     text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT string_agg(code, ', ') INTO v_missing
    FROM unnest(c_posts) AS code
   WHERE NOT EXISTS (SELECT 1 FROM hr.posts p WHERE p.post_code = code);
  IF v_missing IS NOT NULL THEN
    RAISE EXCEPTION 't21_posts failed: missing post(s): % (run migrate.ps1 -Seed)', v_missing;
  END IF;

  SELECT string_agg(post_code, ', ') INTO v_bad
    FROM hr.posts
   WHERE post_code = ANY (c_posts)
     AND (cardinality(allowed_office_levels) = 0 OR NOT allowed_office_levels <@ c_levels);
  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 't21_posts failed: invalid allowed_office_levels for: %', v_bad;
  END IF;

  v_state := NULL;
  BEGIN
    INSERT INTO hr.posts (post_code, name_en, allowed_office_levels)
    VALUES ('t21_regional', 'T21 Regional Post', ARRAY['region']);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't21_posts failed: a post with office level region was inserted';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't21_posts failed: level region expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't21_posts failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't21_posts failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t21_posts
