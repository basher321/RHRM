-- t66_separation: issuing a resignation closes the posting the day before (effective_to
-- = effective_date under '[)'), sets status 'resigned', and current_office_id still
-- shows the last office; a user scoped to that office still sees the employee; a second
-- separation fails (23505); a separation with an open transfer fails (23514); a
-- dismissal without a dismissal punishment fails (23514).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't66_separation';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_viewer  uuid;
  v_vrole   uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_br1     uuid;
  v_br2     uuid;
  v_so      uuid;
  v_post    uuid;
  v_e1      uuid;
  v_e2      uuid;
  v_e3      uuid;
  v_emp     uuid;
  v_sep     uuid;
  v_tr      uuid;
  v_to      date;
  v_status  text;
  v_office  uuid;
  v_count   int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't66_separation failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T66-HO', 'T66 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T66-DV', 'T66 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T66-ZN', 'T66 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T66-B1', 'T66 Branch 1', 'branch', v_zone, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T66-B2', 'T66 Branch 2', 'branch', v_zone, v_dist) RETURNING id INTO v_br2;

  -- Maker: create/edit/approve on service_events and transfers; view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t66_maker', 'T66 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code <> 'employee_records',
         r.resource_code <> 'employee_records'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'service_events', 'transfers');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t66_maker', 'T66 Maker', '$argon2id$t66') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- Viewer scoped to branch 1 only.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t66_viewer', 'T66 Viewer') RETURNING id INTO v_vrole;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view)
  SELECT v_vrole, r.id, true FROM hr.resources r WHERE r.resource_code = 'employee_records';
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t66_viewer', 'T66 Viewer', '$argon2id$t66', v_br1) RETURNING id INTO v_viewer;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_viewer, v_vrole, 'office_tree', v_br1);

  -- Three employees at branch 1, each with a posting and 'employed' status since 2010.
  SELECT id INTO v_so   FROM hr.designations WHERE desig_code = 'so';
  SELECT id INTO v_post FROM hr.posts WHERE post_code = 'second_officer';
  FOR v_count IN 1..3 LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T66-' || v_count, '6600', '1985-01-01', 'ssc', 'male', '2010-01-01', v_br1)
    RETURNING id INTO v_emp;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    VALUES (v_emp, v_br1, v_so, v_post, 'appointment', '2010-01-01');
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF v_count = 1 THEN v_e1 := v_emp; ELSIF v_count = 2 THEN v_e2 := v_emp; ELSE v_e3 := v_emp; END IF;
  END LOOP;

  -- Resignation of employee 1, effective 2026-09-01.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, reason)
  VALUES ('2026-08-15', v_e1, 'resigned', '2026-09-01', 'T66 resignation') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;

  SELECT effective_to INTO v_to FROM hr.employee_postings WHERE employee_id = v_e1;
  IF v_to IS DISTINCT FROM date '2026-09-01' THEN
    RAISE EXCEPTION 't66_separation failed: the posting ends (exclusive) on %, expected 2026-09-01', v_to;
  END IF;
  SELECT st.status_code, e.current_office_id INTO v_status, v_office
    FROM hr.employees e JOIN hr.employment_statuses st ON st.id = e.current_status_id WHERE e.id = v_e1;
  IF v_status IS DISTINCT FROM 'resigned' THEN
    RAISE EXCEPTION 't66_separation failed: status after resignation is %, expected resigned', v_status;
  END IF;
  IF v_office IS DISTINCT FROM v_br1 THEN
    RAISE EXCEPTION 't66_separation failed: current_office_id no longer shows the last office';
  END IF;

  -- The branch-1 viewer still sees the separated employee.
  PERFORM set_config('app.user_id', v_viewer::text, true);
  SELECT count(*) INTO v_count FROM hr.employees WHERE id = v_e1;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't66_separation failed: a user scoped to the last office cannot see the separated employee';
  END IF;

  -- A second separation for employee 1.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date)
  VALUES ('2026-10-01', v_e1, 'terminated', '2026-10-01') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't66_separation failed: a second separation was issued';
  ELSIF v_state <> '23505' THEN
    RAISE EXCEPTION 't66_separation failed: second separation expected unique_violation (23505), got %: %', v_state, v_msg;
  END IF;

  -- Employee 2 has an issued transfer; a separation then fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.transfer_orders (order_date, employee_id, to_office_id, to_post_id)
  VALUES (current_date, v_e2, v_br2, v_post) RETURNING id INTO v_tr;
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date)
  VALUES (current_date, v_e2, 'resigned', current_date) RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.transfer_orders SET status = 'issued' WHERE id = v_tr;
  v_state := NULL;
  BEGIN
    UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't66_separation failed: a separation was issued while a transfer was open';
  ELSIF v_state <> '23514' OR position('open' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't66_separation failed: separation with an open transfer expected 23514 about the open order, got %: %', v_state, v_msg;
  END IF;

  -- Employee 3: dismissal without a dismissal punishment.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date)
  VALUES (current_date, v_e3, 'dismissed', current_date) RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't66_separation failed: a dismissal was issued without a dismissal punishment';
  ELSIF v_state <> '23514' OR position('dismissal' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't66_separation failed: dismissal without punishment expected 23514 about dismissal, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't66_separation failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't66_separation failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t66_separation
