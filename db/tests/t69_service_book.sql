-- t69_service_book: for one employee with a legacy entry, appointment, transfer,
-- promotion, suspension + revoke, charge sheet + decision, punishment and separation,
-- hr.service_book returns all events in date order with the expected particulars text;
-- a draft charge sheet is absent.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't69_service_book';

DO $$
DECLARE
  c_kinds  constant text[] := ARRAY['legacy', 'appointment', 'transfer', 'promotion', 'charge_sheet',
                                    'suspension', 'suspension_revoked', 'charge_sheet_decision',
                                    'punishment', 'separation'];
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_br1     uuid;
  v_br2     uuid;
  v_emp     uuid;
  v_officer uuid;
  v_so      uuid;
  v_post    uuid;
  v_p1      uuid;
  v_p2      uuid;
  v_cs      uuid;
  v_draft   uuid;
  v_id      uuid;
  v_kinds   text[];
  v_text    text;
  v_count   int;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't69_service_book failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T69-HO', 'T69 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T69-DV', 'T69 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T69-ZN', 'T69 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T69-B1', 'T69 Branch 1', 'branch', v_zone, v_dist) RETURNING id INTO v_br1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T69-B2', 'T69 Branch 2', 'branch', v_zone, v_dist) RETURNING id INTO v_br2;

  -- Maker for the orders (create/edit/approve on disciplinary_cases and service_events).
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t69_maker', 'T69 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code <> 'employee_records',
         r.resource_code <> 'employee_records'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'disciplinary_cases', 'service_events');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t69_maker', 'T69 Maker', '$argon2id$t69') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T69-1', '6901', '1970-01-01', 'ssc', 'male', '1995-01-01', v_br1) RETURNING id INTO v_emp;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T69-2', '6902', '1965-01-01', 'ssc', 'female', '1990-01-01', v_br1) RETURNING id INTO v_officer;

  SELECT id INTO v_so   FROM hr.designations WHERE desig_code = 'so';
  SELECT id INTO v_post FROM hr.posts WHERE post_code = 'second_officer';

  -- Legacy entry (paper period), then appointment, transfer and promotion postings.
  INSERT INTO hr.service_book_legacy (employee_id, event_date, particulars)
  VALUES (v_emp, '1993-05-01', 'T69 legacy: probation recorded in the paper book');
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_br1, d.id, v_post, 'appointment', '1995-01-01' FROM hr.designations d WHERE d.desig_code = 'officer'
  RETURNING id INTO v_p1;
  UPDATE hr.employee_postings SET effective_to = '2005-01-01' WHERE id = v_p1;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_br2, d.id, v_post, 'transfer', '2005-01-01' FROM hr.designations d WHERE d.desig_code = 'officer'
  RETURNING id INTO v_p2;
  UPDATE hr.employee_postings SET effective_to = '2015-01-01' WHERE id = v_p2;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  VALUES (v_emp, v_br2, v_so, v_post, 'promotion', '2015-01-01');
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '1995-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Charge sheet issued 2020-02-15 (and a draft that must not appear).
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.charge_sheets (order_no, order_date, employee_id, allegations, source, inquiry_officer_id)
  VALUES ('T69-CS-1', '2020-02-15', v_emp, 'T69 allegation', 'complaint', v_officer) RETURNING id INTO v_cs;
  INSERT INTO hr.charge_sheets (order_no, order_date, employee_id, allegations, source)
  VALUES ('T69-CS-DRAFT', '2021-01-01', v_emp, 'T69 draft allegation', 'other') RETURNING id INTO v_draft;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.charge_sheets SET status = 'issued' WHERE id = v_cs;

  -- Suspension 2020-03-01, revoked (reinstated) 2020-06-01.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.suspensions (order_no, order_date, employee_id, charge_sheet_id, reason, effective_from)
  VALUES ('T69-SU-1', '2020-03-01', v_emp, v_cs, 'T69 pending inquiry', '2020-03-01') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.suspensions SET status = 'issued' WHERE id = v_id;
  UPDATE hr.suspensions
     SET status = 'revoked', revoked_on = '2020-06-01', revoke_outcome = 'reinstated', revoke_order_no = 'T69-REV-1'
   WHERE id = v_id;

  -- Punishment (censure) 2020-08-01, then the decision 'punished' the same day.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.punishments (order_no, order_date, employee_id, charge_sheet_id, punishment_kind, effective_from)
  VALUES ('T69-PU-1', '2020-08-01', v_emp, v_cs, 'censure', '2020-08-01') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.punishments SET status = 'issued' WHERE id = v_id;
  UPDATE hr.charge_sheets
     SET status = 'decided', decision = 'punished', decision_on = '2020-08-01', decision_order_no = 'T69-DEC-1'
   WHERE id = v_cs;

  -- Resignation 2025-06-01.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_no, order_date, employee_id, separation_kind, effective_date)
  VALUES ('T69-SE-1', '2025-05-15', v_emp, 'resigned', '2025-06-01') RETURNING id INTO v_id;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_id;

  -- Event kinds in the order hr.service_book returns them.
  SELECT array_agg(b.event_kind ORDER BY b.n) INTO v_kinds
    FROM hr.service_book(v_emp) WITH ORDINALITY AS b (employee_id, event_date, event_kind, particulars,
                                                     office_name, post_name, designation_name,
                                                     appointment_nature, order_no, remarks, sort_key, n);
  IF v_kinds IS DISTINCT FROM c_kinds THEN
    RAISE EXCEPTION 't69_service_book failed: events came back as %, expected %', v_kinds, c_kinds;
  END IF;

  -- Particulars text.
  SELECT b.particulars INTO v_text FROM hr.service_book(v_emp) b WHERE b.event_kind = 'appointment';
  IF v_text IS DISTINCT FROM 'Appointed as Officer (Second Officer) at T69 Branch 1' THEN
    RAISE EXCEPTION 't69_service_book failed: appointment text is %', v_text;
  END IF;
  SELECT b.particulars INTO v_text FROM hr.service_book(v_emp) b WHERE b.event_kind = 'transfer';
  IF v_text IS DISTINCT FROM 'Transferred to T69 Branch 2 as Second Officer' THEN
    RAISE EXCEPTION 't69_service_book failed: transfer text is %', v_text;
  END IF;
  SELECT b.particulars INTO v_text FROM hr.service_book(v_emp) b WHERE b.event_kind = 'promotion';
  IF v_text IS DISTINCT FROM 'Promoted to Senior Officer at T69 Branch 2' THEN
    RAISE EXCEPTION 't69_service_book failed: promotion text is %', v_text;
  END IF;
  SELECT b.particulars INTO v_text FROM hr.service_book(v_emp) b WHERE b.event_kind = 'suspension';
  IF v_text IS DISTINCT FROM 'Suspended: T69 pending inquiry' THEN
    RAISE EXCEPTION 't69_service_book failed: suspension text is %', v_text;
  END IF;
  SELECT b.particulars INTO v_text FROM hr.service_book(v_emp) b WHERE b.event_kind = 'suspension_revoked';
  IF v_text IS DISTINCT FROM 'Suspension revoked: reinstated' THEN
    RAISE EXCEPTION 't69_service_book failed: revocation text is %', v_text;
  END IF;
  SELECT b.particulars INTO v_text FROM hr.service_book(v_emp) b WHERE b.event_kind = 'charge_sheet_decision';
  IF v_text IS DISTINCT FROM 'Charge sheet decided: punished' THEN
    RAISE EXCEPTION 't69_service_book failed: decision text is %', v_text;
  END IF;
  SELECT b.particulars INTO v_text FROM hr.service_book(v_emp) b WHERE b.event_kind = 'punishment';
  IF v_text IS DISTINCT FROM 'Punishment: censure' THEN
    RAISE EXCEPTION 't69_service_book failed: punishment text is %', v_text;
  END IF;
  SELECT b.particulars INTO v_text FROM hr.service_book(v_emp) b WHERE b.event_kind = 'separation';
  IF v_text IS DISTINCT FROM 'Resigned' THEN
    RAISE EXCEPTION 't69_service_book failed: separation text is %', v_text;
  END IF;

  -- The draft charge sheet is absent.
  SELECT count(*) INTO v_count FROM hr.service_book(v_emp) b WHERE b.order_no = 'T69-CS-DRAFT';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't69_service_book failed: the draft charge sheet appears in the service book';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't69_service_book failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't69_service_book failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t69_service_book
