-- t183_runs: a test normal cycle and its November 2026 calendar insert (is_closed false);
-- a draft officers run scoped to zone A inserts with run_no 'PR-NNNNNN'. For the same
-- payroll and calendar, a run for all offices (scope NULL), for the division (which
-- contains zone A), for zone A again and for a branch of zone A each fail with 23514
-- mentioning 'overlap'. A run for zone B inserts, and the two zone runs coexist with
-- different run numbers.
-- Needs the seed db/seed/021_payroll.sql (payroll 'officers', sequence pay_run_no).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't183_runs';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone_a  uuid;
  v_zone_b  uuid;
  v_br_a    uuid;
  v_payroll uuid;
  v_cycle   uuid;
  v_cal     uuid;
  v_run_a   uuid;
  v_run_b   uuid;
  v_no_a    text;
  v_no_b    text;
  v_closed  boolean;
  v_count   integer;
  v_scope   uuid;
  v_label   text;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't183_runs failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_payroll FROM hr.payrolls WHERE payroll_code = 'officers';
  IF v_payroll IS NULL THEN
    RAISE EXCEPTION 't183_runs failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T183-HO', 'T183 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T183-DV', 'T183 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T183-ZA', 'T183 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T183-ZB', 'T183 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T183-BA', 'T183 Branch A', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;

  -- Maker: payroll_runs view/create/edit, all offices.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t183_maker', 'T183 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r2.id, true, true, true FROM hr.resources r2 WHERE r2.resource_code = 'payroll_runs';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t183_maker', 'T183 Maker', '$argon2id$t183') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- Cycle and calendar.
  INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
  VALUES ('t183_monthly', 'normal', 'T183 Monthly') RETURNING id INTO v_cycle;
  INSERT INTO hr.pay_calendars (cycle_id, period_key, period_start, period_end, pay_date)
  VALUES (v_cycle, '2026-11', '2026-11-01', '2026-11-30', '2026-11-30') RETURNING id INTO v_cal;
  SELECT is_closed INTO v_closed FROM hr.pay_calendars WHERE id = v_cal;
  IF v_closed IS DISTINCT FROM false THEN
    RAISE EXCEPTION 't183_runs failed: a new calendar has is_closed %, expected false', v_closed;
  END IF;

  -- Zone A run.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_zone_a) RETURNING id, run_no INTO v_run_a, v_no_a;
  IF v_no_a !~ '^PR-[0-9]{6}$' THEN
    RAISE EXCEPTION 't183_runs failed: run_no %, expected PR-NNNNNN', v_no_a;
  END IF;
  IF (SELECT status FROM hr.pay_runs WHERE id = v_run_a) <> 'draft'
     OR (SELECT created_by FROM hr.pay_runs WHERE id = v_run_a) IS DISTINCT FROM v_maker THEN
    RAISE EXCEPTION 't183_runs failed: a new run is not draft or created_by is not the maker';
  END IF;

  -- Overlapping scopes fail.
  FOR r IN SELECT * FROM (VALUES (NULL::uuid, 'all offices', 1), (v_div, 'the division', 2),
                                 (v_zone_a, 'zone A again', 3), (v_br_a, 'a branch of zone A', 4)) AS t (scope, label, n)
           ORDER BY n
  LOOP
    v_scope := r.scope;
    v_label := r.label;
    v_state := NULL;
    BEGIN
      INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id) VALUES (v_payroll, v_cal, v_scope);
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
    END;
    IF v_state IS NULL THEN
      RAISE EXCEPTION 't183_runs failed: a run for % was created beside the zone A run', v_label;
    ELSIF v_state <> '23514' OR v_msg NOT LIKE '%overlap%' THEN
      RAISE EXCEPTION 't183_runs failed: run for % expected 23514 "overlap", got %: %', v_label, v_state, v_msg;
    END IF;
  END LOOP;

  -- Zone B coexists.
  INSERT INTO hr.pay_runs (payroll_id, calendar_id, office_scope_id)
  VALUES (v_payroll, v_cal, v_zone_b) RETURNING id, run_no INTO v_run_b, v_no_b;
  SELECT count(*) INTO v_count FROM hr.pay_runs
   WHERE payroll_id = v_payroll AND calendar_id = v_cal AND status <> 'cancelled';
  IF v_count <> 2 OR v_no_b = v_no_a THEN
    RAISE EXCEPTION 't183_runs failed: % runs for the calendar (run numbers % and %), expected 2 different', v_count,
      v_no_a, v_no_b;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't183_runs failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't183_runs failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t183_runs
