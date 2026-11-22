-- t140_service_book: an issued reward ('T140 Best Branch', Tk 5,000 on 2025-03-01)
-- appears in hr.service_book as event_kind 'achievement' with the particulars
-- 'Reward: T140 Best Branch, Tk 5,000' and the posting office; a draft reward
-- ('T140 Draft') does not appear.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't140_service_book';

DO $$
DECLARE
  v_sa     uuid;
  v_maker  uuid;
  v_role   uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_id     uuid;
  v_n      integer;
  v_text   text;
  v_office text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't140_service_book failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T140-HO', 'T140 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T140-DV', 'T140 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T140-ZN', 'T140 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T140-BR', 'T140 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.roles (role_code, name_en) VALUES ('t140_maker', 'T140 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code = 'rewards', r.resource_code = 'rewards'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'rewards');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t140_maker', 'T140 Maker', '$argon2id$t140') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T140-1', '1401', '1985-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.achievements (employee_id, achievement_kind, subject, achievement_date, reward_amount_poisha, order_no)
  VALUES (v_emp, 'reward', 'T140 Best Branch', '2025-03-01', 500000, 'T140-ORD-1') RETURNING id INTO v_id;
  INSERT INTO hr.achievements (employee_id, achievement_kind, subject, achievement_date, reward_amount_poisha)
  VALUES (v_emp, 'reward', 'T140 Draft', '2025-04-01', 100000);
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.achievements SET status = 'issued' WHERE id = v_id;

  SELECT count(*) INTO v_n FROM hr.service_book(v_emp) b WHERE b.event_kind = 'achievement';
  IF v_n <> 1 THEN
    RAISE EXCEPTION 't140_service_book failed: % achievement rows in the service book, expected 1 (issued only)', v_n;
  END IF;
  SELECT b.particulars, b.office_name INTO v_text, v_office
    FROM hr.service_book(v_emp) b WHERE b.event_kind = 'achievement';
  IF v_text IS DISTINCT FROM 'Reward: T140 Best Branch, Tk 5,000' OR v_office IS DISTINCT FROM 'T140 Branch' THEN
    RAISE EXCEPTION 't140_service_book failed: achievement row is "%" at "%", expected "Reward: T140 Best Branch, Tk 5,000" at "T140 Branch"',
      v_text, v_office;
  END IF;
  IF EXISTS (SELECT 1 FROM hr.service_book(v_emp) b WHERE b.particulars LIKE '%T140 Draft%') THEN
    RAISE EXCEPTION 't140_service_book failed: the draft reward appears in the service book';
  END IF;
  -- The other rows are unchanged: the appointment is still there.
  IF NOT EXISTS (SELECT 1 FROM hr.service_book(v_emp) b WHERE b.event_kind = 'appointment') THEN
    RAISE EXCEPTION 't140_service_book failed: the appointment row is missing from the service book';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't140_service_book failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't140_service_book failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t140_service_book
