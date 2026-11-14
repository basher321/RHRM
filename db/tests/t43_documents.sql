-- t43_documents: a gif or an 11 MB document fails (check_violation 23514; also the
-- 10,485,761-byte edge case); a document of an employee the user cannot see is not
-- visible.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't43_documents';

DO $$
DECLARE
  c_sha    constant text := repeat('a', 64);
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone1  uuid;
  v_zone2  uuid;
  v_e1     uuid;
  v_e2     uuid;
  v_doc1   uuid;
  v_doc2   uuid;
  v_res    uuid;
  v_role   uuid;
  v_user   uuid;
  v_count  int;
  v_case   record;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't43_documents failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T43-HO', 'T43 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T43-DV', 'T43 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T43-Z1', 'T43 Zone 1', 'zone', v_div, v_dist) RETURNING id INTO v_zone1;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T43-Z2', 'T43 Zone 2', 'zone', v_div, v_dist) RETURNING id INTO v_zone2;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T43-1', '4301', '1985-01-01', 'ssc', 'male', '2010-01-01', v_zone1) RETURNING id INTO v_e1;
  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T43-2', '4302', '1986-01-01', 'ssc', 'female', '2011-01-01', v_zone2) RETURNING id INTO v_e2;

  -- Rejected documents: gif, 11 MB, and one byte over 10 MB.
  FOR v_case IN
    SELECT * FROM (VALUES
      ('gif',         'image/gif',       1000::bigint),
      ('11 MB',       'application/pdf', 11534336::bigint),
      ('10485761 B',  'application/pdf', 10485761::bigint)
    ) AS c (label, mime, size)
  LOOP
    v_state := NULL;
    BEGIN
      INSERT INTO hr.documents (employee_id, doc_kind, title, file_name, mime_type, size_bytes, sha256, storage_key)
      VALUES (v_e1, 'other', 'T43 ' || v_case.label, 't43.bin', v_case.mime, v_case.size, c_sha,
              't43/' || v_case.label);
    EXCEPTION WHEN OTHERS THEN
      GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
    END;
    IF v_state IS NULL THEN
      RAISE EXCEPTION 't43_documents failed: a % document was accepted', v_case.label;
    ELSIF v_state <> '23514' THEN
      RAISE EXCEPTION 't43_documents failed: % document expected check_violation (23514), got %: %', v_case.label, v_state, v_msg;
    END IF;
  END LOOP;

  -- Valid documents for an employee of each zone.
  INSERT INTO hr.documents (employee_id, doc_kind, title, file_name, mime_type, size_bytes, sha256, storage_key)
  VALUES (v_e1, 'certificate', 'T43 Zone 1 doc', 't43-1.pdf', 'application/pdf', 2048, c_sha, 't43/zone1.pdf')
  RETURNING id INTO v_doc1;
  INSERT INTO hr.documents (employee_id, doc_kind, title, file_name, mime_type, size_bytes, sha256, storage_key)
  VALUES (v_e2, 'certificate', 'T43 Zone 2 doc', 't43-2.pdf', 'application/pdf', 2048, c_sha, 't43/zone2.pdf')
  RETURNING id INTO v_doc2;

  -- A zone 1 user with employee_records view.
  SELECT id INTO v_res FROM hr.resources WHERE resource_code = 'employee_records';
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t43_viewer', 'T43 Viewer') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view) VALUES (v_role, v_res, true);
  INSERT INTO hr.app_users (username, display_name, password_hash, home_office_id)
  VALUES ('t43_zone_user', 'T43 Zone User', '$argon2id$t43', v_zone1) RETURNING id INTO v_user;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)
  VALUES (v_user, v_role, 'office_tree', v_zone1);

  PERFORM set_config('app.user_id', v_user::text, true);
  SELECT count(*) INTO v_count FROM hr.documents WHERE id = v_doc1;
  IF v_count <> 1 THEN
    RAISE EXCEPTION 't43_documents failed: the zone user cannot see a document of its own zone';
  END IF;
  SELECT count(*) INTO v_count FROM hr.documents WHERE id = v_doc2;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't43_documents failed: the zone user sees a document of an employee it cannot see';
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't43_documents failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't43_documents failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t43_documents
