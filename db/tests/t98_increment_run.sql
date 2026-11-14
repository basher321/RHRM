-- t98_increment_run: on 2025-07-01 the dry run shows grade 9 step 2 (2310000) going to
-- step 3 (2426000), a 2025-02-01 joiner short_service, a top-step employee at_max and a
-- suspended one not_active; the real run creates draft batch INC-2025 with a draft for
-- the eligible employee; the maker cannot issue the batch (23514); the checker issues it
-- and current pay updates; a second real run fails (23505 "already exists") while a dry
-- run reports already_done; the date 2025-06-30 fails (22023 "is not an increment date").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't98_increment_run';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_g9      uuid;
  v_emp     uuid[] := '{}';
  v_id      uuid;
  v_sh      uuid;
  v_batch   hr.pay_fixation_batches%ROWTYPE;
  v_row     record;
  v_count   int;
  v_basic   bigint;
  v_outcome text;
  v_state   text;
  v_msg     text;
  r         record;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't98_increment_run failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T98-HO', 'T98 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T98-DV', 'T98 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T98-ZN', 'T98 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T98-BR', 'T98 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- The maker also holds approve, so the batch maker-checker rule itself is tested.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t98_maker', 'T98 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r2.id, true, r2.resource_code = 'pay_fixation', r2.resource_code = 'pay_fixation',
         r2.resource_code = 'pay_fixation'
    FROM hr.resources r2 WHERE r2.resource_code IN ('employee_records', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t98_maker', 'T98 Maker', '$argon2id$t98') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  SELECT g.id INTO v_g9 FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE s.is_current AND g.grade_no = 9;

  -- 1 eligible (step 2 from 2024-07-01), 2 joined 2025-02-01 (step 1), 3 top step 19,
  -- 4 step 5 and suspended from 2025-05-01.
  FOR r IN
    SELECT * FROM (VALUES
      (1, DATE '1990-01-01', DATE '2020-01-01', 2::smallint,  DATE '2024-07-01'),
      (2, DATE '1998-01-01', DATE '2025-02-01', 1::smallint,  DATE '2025-02-01'),
      (3, DATE '1970-01-01', DATE '1995-01-01', 19::smallint, DATE '2015-07-01'),
      (4, DATE '1985-01-01', DATE '2010-01-01', 5::smallint,  DATE '2020-07-01')
    ) AS t (n, dob, joined, step, fix_from)
    ORDER BY n
  LOOP
    PERFORM set_config('app.user_id', v_sa::text, true);
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T98-' || r.n, '980' || r.n, r.dob, 'ssc', 'male', r.joined, v_branch) RETURNING id INTO v_id;
    v_emp := v_emp || v_id;
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, r.joined FROM hr.employment_statuses s WHERE s.status_code = 'employed'
    RETURNING id INTO v_sh;
    IF r.n = 4 THEN
      UPDATE hr.employee_status_history SET effective_to = '2025-05-01' WHERE id = v_sh;
      INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
      SELECT v_id, s.id, '2025-05-01' FROM hr.employment_statuses s WHERE s.status_code = 'suspended';
    END IF;

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
    SELECT v_id, v_g9, r.step, st.basic_poisha, 'initial', r.fix_from
      FROM hr.pay_grade_steps st WHERE st.pay_grade_id = v_g9 AND st.step_no = r.step
    RETURNING id INTO v_id;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_id;
  END LOOP;

  -- Dry run.
  PERFORM set_config('app.user_id', v_maker::text, true);
  SELECT * INTO v_row FROM hr.run_annual_increments('2025-07-01', true) x WHERE x.employee_id = v_emp[1];
  IF v_row.outcome IS DISTINCT FROM 'increment' OR v_row.from_step IS DISTINCT FROM 2::smallint
     OR v_row.to_step IS DISTINCT FROM 3::smallint OR v_row.from_basic_poisha IS DISTINCT FROM 2310000::bigint
     OR v_row.to_basic_poisha IS DISTINCT FROM 2426000::bigint THEN
    RAISE EXCEPTION 't98_increment_run failed: eligible employee got % (step % -> %, basic % -> %)',
      v_row.outcome, v_row.from_step, v_row.to_step, v_row.from_basic_poisha, v_row.to_basic_poisha;
  END IF;
  SELECT x.outcome INTO v_outcome FROM hr.run_annual_increments('2025-07-01', true) x WHERE x.employee_id = v_emp[2];
  IF v_outcome IS DISTINCT FROM 'short_service' THEN
    RAISE EXCEPTION 't98_increment_run failed: the 2025-02-01 joiner got %, expected short_service', v_outcome;
  END IF;
  SELECT x.outcome INTO v_outcome FROM hr.run_annual_increments('2025-07-01', true) x WHERE x.employee_id = v_emp[3];
  IF v_outcome IS DISTINCT FROM 'at_max' THEN
    RAISE EXCEPTION 't98_increment_run failed: the top-step employee got %, expected at_max', v_outcome;
  END IF;
  SELECT x.outcome INTO v_outcome FROM hr.run_annual_increments('2025-07-01', true) x WHERE x.employee_id = v_emp[4];
  IF v_outcome IS DISTINCT FROM 'not_active' THEN
    RAISE EXCEPTION 't98_increment_run failed: the suspended employee got %, expected not_active', v_outcome;
  END IF;

  -- Real run: batch INC-2025 with a draft for the eligible employee only.
  PERFORM count(*) FROM hr.run_annual_increments('2025-07-01', false);
  SELECT * INTO v_batch FROM hr.pay_fixation_batches WHERE batch_code = 'INC-2025';
  IF v_batch.id IS NULL OR v_batch.status <> 'draft' OR v_batch.batch_kind <> 'annual_increment' THEN
    RAISE EXCEPTION 't98_increment_run failed: batch INC-2025 is missing or not a draft annual_increment batch';
  END IF;
  SELECT count(*) INTO v_count FROM hr.pay_fixations f
   WHERE f.batch_id = v_batch.id AND f.status = 'draft' AND f.employee_id = ANY (v_emp);
  IF v_count <> 1 OR NOT EXISTS (SELECT 1 FROM hr.pay_fixations f
                                  WHERE f.batch_id = v_batch.id AND f.employee_id = v_emp[1]
                                    AND f.step_no = 3 AND f.basic_poisha = 2426000
                                    AND f.effective_from = '2025-07-01') THEN
    RAISE EXCEPTION 't98_increment_run failed: batch has % test drafts, expected 1 (step 3 for the eligible employee)', v_count;
  END IF;

  -- The maker cannot issue the batch.
  v_state := NULL;
  BEGIN
    UPDATE hr.pay_fixation_batches SET status = 'issued' WHERE id = v_batch.id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't98_increment_run failed: the maker issued their own batch';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%maker cannot issue their own pay fixation batch%' THEN
    RAISE EXCEPTION 't98_increment_run failed: maker issuing the batch expected 23514 "maker cannot issue", got %: %', v_state, v_msg;
  END IF;

  -- The checker issues the batch; current pay updates.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixation_batches SET status = 'issued' WHERE id = v_batch.id;
  SELECT current_basic_poisha INTO v_basic FROM hr.employees WHERE id = v_emp[1];
  IF v_basic IS DISTINCT FROM 2426000 THEN
    RAISE EXCEPTION 't98_increment_run failed: after issuing the batch current_basic_poisha is %, expected 2426000', v_basic;
  END IF;

  -- A second real run fails; a dry run still reports already_done.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    PERFORM count(*) FROM hr.run_annual_increments('2025-07-01', false);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't98_increment_run failed: a second real run for 2025-07-01 was accepted';
  ELSIF v_state <> '23505' OR v_msg NOT LIKE '%INC-2025 already exists%' THEN
    RAISE EXCEPTION 't98_increment_run failed: second real run expected 23505 "INC-2025 already exists", got %: %', v_state, v_msg;
  END IF;
  SELECT x.outcome INTO v_outcome FROM hr.run_annual_increments('2025-07-01', true) x WHERE x.employee_id = v_emp[1];
  IF v_outcome IS DISTINCT FROM 'already_done' THEN
    RAISE EXCEPTION 't98_increment_run failed: after the run the dry run reports %, expected already_done', v_outcome;
  END IF;

  -- Not an increment date.
  v_state := NULL;
  BEGIN
    PERFORM count(*) FROM hr.run_annual_increments('2025-06-30', true);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't98_increment_run failed: 2025-06-30 was accepted as an increment date';
  ELSIF v_state <> '22023' OR v_msg NOT LIKE '%is not an increment date%' THEN
    RAISE EXCEPTION 't98_increment_run failed: 2025-06-30 expected 22023 "is not an increment date", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't98_increment_run failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't98_increment_run failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t98_increment_run
