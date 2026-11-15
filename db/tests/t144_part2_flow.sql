-- t144_part2_flow: part_2 observations. Issuing a show cause (by a second user) moves
-- the observation to show_cause_issued; the addressed employee's own user replies and it
-- moves to reply_received; after a 'not_satisfactory' decision it is reclassified to
-- part_1 with a reason (status back to classified); after a 'satisfactory' decision
-- reclassification fails (23514 "not_satisfactory"); that observation then settles.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't144_part2_flow';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_self    uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_emp     uuid;
  v_obs     uuid[] := '{}';
  v_sc      uuid[] := '{}';
  v_id      uuid;
  v_row     hr.audit_observations%ROWTYPE;
  v_status  text;
  i         int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't144_part2_flow failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T144-HO', 'T144 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T144-DV', 'T144 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T144-ZN', 'T144 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T144-BR', 'T144 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t144_maker', 'T144 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'audit_observations', r.resource_code = 'audit_observations'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'audit_observations');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t144_maker', 'T144 Maker', '$argon2id$t144') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- The addressed employee and their own user.
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T144-1', '1441', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t144_self', 'T144 Employee', '$argon2id$t144s', v_emp) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';

  -- Two part_2 observations, each with a show cause issued and replied.
  FOR i IN 1..2 LOOP
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.audit_observations (source_kind, raised_by_kind, raised_by_office_id, concerned_office_id,
                                       title, description)
    VALUES ('complaint', 'icc', v_div, v_branch, 'T144 complaint ' || i, 'T144 irregular loan file')
    RETURNING id INTO v_id;
    v_obs := v_obs || v_id;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.audit_observations SET status = 'classified', icc_part = 'part_2' WHERE id = v_id;

    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.show_causes (observation_id, to_employee_id, subject, details)
    VALUES (v_obs[i], v_emp, 'T144 show cause ' || i, 'T144 explain the loan file') RETURNING id INTO v_id;
    v_sc := v_sc || v_id;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.show_causes SET status = 'issued', reply_due_date = '2026-12-31' WHERE id = v_id;
    SELECT status INTO v_status FROM hr.audit_observations WHERE id = v_obs[i];
    IF v_status IS DISTINCT FROM 'show_cause_issued' THEN
      RAISE EXCEPTION 't144_part2_flow failed: after issuing the show cause the observation is %, expected show_cause_issued', v_status;
    END IF;

    PERFORM set_config('app.user_id', v_self::text, true);
    UPDATE hr.show_causes SET status = 'replied', reply_text = 'T144 reply ' || i, reply_received_on = '2026-11-10'
     WHERE id = v_id;
    PERFORM set_config('app.user_id', v_sa::text, true);
    SELECT status INTO v_status FROM hr.audit_observations WHERE id = v_obs[i];
    IF v_status IS DISTINCT FROM 'reply_received' THEN
      RAISE EXCEPTION 't144_part2_flow failed: after the reply the observation is %, expected reply_received', v_status;
    END IF;
  END LOOP;

  -- Observation 1: not_satisfactory -> reclassified to part_1.
  UPDATE hr.show_causes SET status = 'decided', decision = 'not_satisfactory' WHERE id = v_sc[1];
  UPDATE hr.audit_observations
     SET icc_part = 'part_1', status = 'classified', reclassify_reason = 'T144 reply not acceptable'
   WHERE id = v_obs[1];
  SELECT * INTO v_row FROM hr.audit_observations WHERE id = v_obs[1];
  IF v_row.icc_part IS DISTINCT FROM 'part_1' OR v_row.status IS DISTINCT FROM 'classified' THEN
    RAISE EXCEPTION 't144_part2_flow failed: after reclassification the observation is % / %, expected part_1 / classified',
      v_row.icc_part, v_row.status;
  END IF;

  -- Observation 2: satisfactory -> reclassification fails, then it settles.
  UPDATE hr.show_causes SET status = 'decided', decision = 'satisfactory' WHERE id = v_sc[2];
  v_state := NULL;
  BEGIN
    UPDATE hr.audit_observations
       SET icc_part = 'part_1', status = 'classified', reclassify_reason = 'T144 try'
     WHERE id = v_obs[2];
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't144_part2_flow failed: reclassification after a satisfactory decision was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%not_satisfactory%' THEN
    RAISE EXCEPTION 't144_part2_flow failed: reclassify after satisfactory expected 23514 "not_satisfactory", got %: %', v_state, v_msg;
  END IF;

  PERFORM set_config('app.user_id', v_maker::text, true);
  UPDATE hr.audit_observations
     SET status = 'settled', settled_on = '2026-11-12', settlement_note = 'T144 explanation accepted'
   WHERE id = v_obs[2];
  SELECT status INTO v_status FROM hr.audit_observations WHERE id = v_obs[2];
  IF v_status IS DISTINCT FROM 'settled' THEN
    RAISE EXCEPTION 't144_part2_flow failed: the part_2 observation is %, expected settled', v_status;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't144_part2_flow failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't144_part2_flow failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t144_part2_flow
