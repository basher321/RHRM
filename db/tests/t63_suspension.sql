-- t63_suspension: the maker cannot issue (23514); the checker issues -> status
-- 'suspended'; a second issued suspension fails (23514); issuing a transfer for that
-- employee now fails (23514); revoking with 'reinstated' restores 'employed'.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't63_suspension';

DO $$
DECLARE
  v_sa     uuid;
  v_maker  uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_br1    uuid;
  v_br2    uuid;
  v_emp    uuid;
  v_so     uuid;
  v_post   uuid;
  v_sus1   uuid;
  v_sus2   uuid;
  v_tr     uuid;
  v_status text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't63_suspension failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  -- Offices: division > zone > two branches.
  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T63-HO', 'T63 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T63-DV', 'T63 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T63-ZN', 'T63 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T63-B1', 'T63 Branch 1', 'branch', v_zone, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T63-B2', 'T63 Branch 2', 'branch', v_zone, v_dist) RETURNING id INTO v_br2;

  -- Maker: create, edit and approve (so the maker-checker rule itself is tested).
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t63_maker', 'T63 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code <> 'employee_records',
         r.resource_code <> 'employee_records'
    FROM hr.resources r
   WHERE r.resource_code IN ('employee_records', 'disciplinary_cases', 'transfers');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t63_maker', 'T63 Maker', '$argon2id$t63') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- Employee: posting and 'employed' status since 2010.
  SELECT id INTO v_so   FROM hr.designations WHERE desig_code = 'so';
  SELECT id INTO v_post FROM hr.posts WHERE post_code = 'second_officer';
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T63-1', '6301', '1985-01-01', 'ssc', 'male', '2010-01-01', v_br1) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_emp, v_br1, v_so, v_post, 'appointment', '2010-01-01');
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Maker creates a suspension and tries to issue it.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.suspensions (order_date, employee_id, reason, effective_from)
  VALUES ('2026-05-01', v_emp, 'T63 pending inquiry', '2026-05-01') RETURNING id INTO v_sus1;
  v_state := NULL;
  BEGIN
    UPDATE hr.suspensions SET status = 'issued' WHERE id = v_sus1;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't63_suspension failed: the maker issued their own suspension';
  ELSIF v_state <> '23514' OR position('maker' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't63_suspension failed: maker issue expected 23514 about the maker, got %: %', v_state, v_msg;
  END IF;

  -- Checker issues: status becomes 'suspended'.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.suspensions SET status = 'issued' WHERE id = v_sus1;
  SELECT st.status_code INTO v_status
    FROM hr.employees e JOIN hr.employment_statuses st ON st.id = e.current_status_id WHERE e.id = v_emp;
  IF v_status IS DISTINCT FROM 'suspended' THEN
    RAISE EXCEPTION 't63_suspension failed: after issue the status is %, expected suspended', v_status;
  END IF;

  -- A second suspension cannot be issued.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.suspensions (order_date, employee_id, reason, effective_from)
  VALUES ('2026-05-10', v_emp, 'T63 second suspension', '2026-05-10') RETURNING id INTO v_sus2;
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.suspensions SET status = 'issued' WHERE id = v_sus2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't63_suspension failed: a second suspension was issued';
  ELSIF v_state <> '23514' THEN
    RAISE EXCEPTION 't63_suspension failed: second suspension expected check_violation (23514), got %: %', v_state, v_msg;
  END IF;

  -- A transfer for the suspended employee cannot be issued.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.transfer_orders (order_date, employee_id, to_office_id, to_post_id)
  VALUES (current_date, v_emp, v_br2, v_post) RETURNING id INTO v_tr;
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.transfer_orders SET status = 'issued' WHERE id = v_tr;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't63_suspension failed: a transfer was issued for a suspended employee';
  ELSIF v_state <> '23514' OR position('active' IN v_msg) = 0 THEN
    RAISE EXCEPTION 't63_suspension failed: transfer of a suspended employee expected 23514 about active status, got %: %', v_state, v_msg;
  END IF;

  -- Revoke with 'reinstated': status back to 'employed'.
  UPDATE hr.suspensions
     SET status = 'revoked', revoked_on = '2026-06-01', revoke_outcome = 'reinstated',
         revoke_order_no = 'T63-REV-1'
   WHERE id = v_sus1;
  SELECT st.status_code INTO v_status
    FROM hr.employees e JOIN hr.employment_statuses st ON st.id = e.current_status_id WHERE e.id = v_emp;
  IF v_status IS DISTINCT FROM 'employed' THEN
    RAISE EXCEPTION 't63_suspension failed: after revoking the status is %, expected employed', v_status;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't63_suspension failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't63_suspension failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t63_suspension
