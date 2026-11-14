-- t123_access: a self-service user applies for their own leave and sees their own
-- balance, but cannot approve it (42501 "needs approve on leave"); a zone user (office
-- tree of zone A) sees zone A's applications and none from zone B.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't123_access';

DO $$
DECLARE
  v_sa      uuid;
  v_self    uuid;
  v_zoneu   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone_a  uuid;
  v_zone_b  uuid;
  v_br_a    uuid;
  v_br_b    uuid;
  v_es      uuid;
  v_ea      uuid;
  v_eb      uuid;
  v_id      uuid;
  v_app     uuid;
  v_earned  uuid;
  v_text    text;
  v_count   integer;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't123_access failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T123-HO', 'T123 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T123-DV', 'T123 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T123-ZA', 'T123 Zone A', 'zone', v_div, v_dist) RETURNING id INTO v_zone_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T123-ZB', 'T123 Zone B', 'zone', v_div, v_dist) RETURNING id INTO v_zone_b;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T123-BA', 'T123 Branch A', 'branch', v_zone_a, v_dist) RETURNING id INTO v_br_a;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T123-BB', 'T123 Branch B', 'branch', v_zone_b, v_dist) RETURNING id INTO v_br_b;

  -- Employees: S (self-service) and A at branch A, B at branch B.
  FOR r IN SELECT * FROM (VALUES ('S', 1), ('A', 2), ('B', 3)) AS t (tag, n) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T123-' || r.tag, '123' || r.n, '1990-01-01', 'ssc', 'male', '2020-01-01',
            CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END)
    RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, CASE r.tag WHEN 'B' THEN v_br_b ELSE v_br_a END, d.id, p.id, 'appointment', '2020-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2020-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    CASE r.tag WHEN 'S' THEN v_es := v_id; WHEN 'A' THEN v_ea := v_id; ELSE v_eb := v_id; END CASE;
  END LOOP;
  SELECT id INTO v_earned FROM hr.leave_types WHERE leave_code = 'earned_full';
  INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100, remarks)
  VALUES (v_es, v_earned, '2026-01-01', 'opening', 'credit', 1000, 'T123 opening');

  -- Applications for A and B, submitted by superadmin.
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_ea, v_earned, '2026-12-01', '2026-12-02', 'T123 A');
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_eb, v_earned, '2026-12-01', '2026-12-02', 'T123 B');

  -- Users: self-service for S; zone A viewer.
  INSERT INTO hr.app_users (username, display_name, password_hash, employee_id)
  VALUES ('t123_self', 'T123 Employee', '$argon2id$t123s', v_es) RETURNING id INTO v_self;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
  SELECT v_self, ro.id, 'own_record' FROM hr.roles ro WHERE ro.role_code = 'employee_self_service';
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t123_zone', 'T123 Zone Viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_role, res.id, true FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'leave');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t123_zone', 'T123 Zone User', '$argon2id$t123z') RETURNING id INTO v_zoneu;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id) VALUES (v_zoneu, v_role, 'office_tree', v_zone_a);

  -- Self-service: apply, see own balance, cannot approve.
  PERFORM set_config('app.user_id', v_self::text, true);
  INSERT INTO hr.leave_applications (employee_id, leave_type_id, from_date, to_date, reason)
  VALUES (v_es, v_earned, '2026-12-01', '2026-12-02', 'T123 own leave') RETURNING id INTO v_app;
  SELECT balance_text INTO v_text FROM hr.v_leave_balances WHERE employee_id = v_es AND leave_code = 'earned_full';
  IF v_text IS DISTINCT FROM '10.00' THEN
    RAISE EXCEPTION 't123_access failed: the self-service user sees own balance %, expected 10.00', v_text;
  END IF;
  SELECT count(*) INTO v_count FROM hr.v_leave_balances WHERE employee_id <> v_es;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't123_access failed: the self-service user sees % balances of other employees', v_count;
  END IF;
  v_state := NULL;
  BEGIN
    UPDATE hr.leave_applications SET status = 'approved' WHERE id = v_app;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't123_access failed: the self-service user approved their own leave';
  ELSIF v_state <> '42501' OR v_msg NOT LIKE '%needs approve on leave%' THEN
    RAISE EXCEPTION 't123_access failed: self approval expected 42501 "needs approve on leave", got %: %', v_state, v_msg;
  END IF;

  -- Zone A user: S and A, not B.
  PERFORM set_config('app.user_id', v_zoneu::text, true);
  SELECT count(*) INTO v_count FROM hr.leave_applications WHERE employee_id IN (v_es, v_ea);
  IF v_count <> 2 THEN
    RAISE EXCEPTION 't123_access failed: the zone user sees % zone A applications, expected 2', v_count;
  END IF;
  SELECT count(*) INTO v_count FROM hr.leave_applications WHERE employee_id = v_eb;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't123_access failed: the zone user sees % zone B applications, expected 0', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't123_access failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't123_access failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t123_access
