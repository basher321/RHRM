-- t139_achievement: the maker (rewards view, create, edit, approve) records a reward of
-- Tk 5,000; its office is the employee's posting office on the achievement date. The
-- maker cannot issue it (different-user rule); a checker with approve issues it. A
-- reward amount on a special_achievement fails (23514 on achievements_reward_amount_ck);
-- an issued row cannot change.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't139_achievement';

DO $$
DECLARE
  v_sa     uuid;
  v_maker  uuid;
  v_chk    uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_br1    uuid;
  v_br2    uuid;
  v_emp    uuid;
  v_id     uuid;
  v_row    hr.achievements%ROWTYPE;
  v_state  text;
  v_msg    text;
  v_con    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't139_achievement failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T139-HO', 'T139 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T139-DV', 'T139 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T139-ZN', 'T139 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T139-B1', 'T139 Branch 1', 'branch', v_zone, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T139-B2', 'T139 Branch 2', 'branch', v_zone, v_dist) RETURNING id INTO v_br2;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t139_rewards', 'T139 Rewards') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code = 'rewards', r.resource_code = 'rewards', r.resource_code = 'rewards'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'rewards');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t139_maker', 'T139 Maker', '$argon2id$t139a') RETURNING id INTO v_maker;
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t139_chk', 'T139 Checker', '$argon2id$t139b') RETURNING id INTO v_chk;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices'), (v_chk, v_role, 'all_offices');

  -- Branch 1 from 2010, branch 2 from 2024-01-01.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T139-1', '1391', '1985-01-01', 'ssc', 'male', '2010-01-01', v_br1) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from, effective_to)
  SELECT v_emp, v_br1, d.id, p.id, 'appointment', '2010-01-01', '2024-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_br2, d.id, p.id, 'transfer', '2024-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- The maker records a reward dated 2023-06-01 (at branch 1).
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.achievements (employee_id, achievement_kind, subject, achievement_date, reward_amount_poisha)
  VALUES (v_emp, 'reward', 'T139 Best Recovery', '2023-06-01', 500000) RETURNING id INTO v_id;
  SELECT * INTO v_row FROM hr.achievements WHERE id = v_id;
  IF v_row.office_id IS DISTINCT FROM v_br1 OR v_row.status <> 'draft' THEN
    RAISE EXCEPTION 't139_achievement failed: new reward has office % and status %, expected branch 1 and draft',
      v_row.office_id, v_row.status;
  END IF;

  -- The maker cannot issue it.
  v_state := NULL;
  BEGIN
    UPDATE hr.achievements SET status = 'issued' WHERE id = v_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '23514' OR v_msg NOT LIKE '%maker cannot issue%' THEN
    RAISE EXCEPTION 't139_achievement failed: the maker issuing expected 23514 "maker cannot issue", got %: %', v_state, v_msg;
  END IF;

  -- A checker issues it.
  PERFORM set_config('app.user_id', v_chk::text, true);
  UPDATE hr.achievements SET status = 'issued' WHERE id = v_id;
  SELECT * INTO v_row FROM hr.achievements WHERE id = v_id;
  IF v_row.status <> 'issued' OR v_row.issued_by IS DISTINCT FROM v_chk OR v_row.issued_at IS NULL THEN
    RAISE EXCEPTION 't139_achievement failed: after issuing: status %, issued_by %', v_row.status, v_row.issued_by;
  END IF;

  -- A reward amount on a special achievement fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.achievements (employee_id, achievement_kind, subject, achievement_date, reward_amount_poisha)
    VALUES (v_emp, 'special_achievement', 'T139 Special', '2025-01-10', 100000);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_con = CONSTRAINT_NAME;
  END;
  IF v_state IS DISTINCT FROM '23514' OR v_con IS DISTINCT FROM 'achievements_reward_amount_ck' THEN
    RAISE EXCEPTION 't139_achievement failed: amount on special_achievement expected 23514 on achievements_reward_amount_ck, got % on %: %',
      v_state, v_con, v_msg;
  END IF;

  -- An issued row cannot change.
  v_state := NULL;
  BEGIN
    UPDATE hr.achievements SET subject = 'T139 Changed' WHERE id = v_id;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS DISTINCT FROM '23514' OR v_msg NOT LIKE '%can no longer change%' THEN
    RAISE EXCEPTION 't139_achievement failed: changing an issued row expected 23514 "can no longer change", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't139_achievement failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't139_achievement failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t139_achievement
