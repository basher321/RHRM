-- t201_signature: authorised signature numbers (25.h).
--   * A draft created by the maker gets signature_no 'S-NNNNN'.
--   * The maker (who holds employee_records approve, so the maker-checker rule is what
--     stops them) cannot issue it: 23514 'creator cannot approve'; superadmin issues it.
--   * A second signature for the same employee cannot become active: 23505 on the
--     partial unique index authorised_signatures_one_active_uq.
--   * Cancelling without a reason fails (23514 mentioning 'cancel_reason'); the issuer
--     (superadmin) cannot cancel (23514 'issuer cannot cancel'); a third user cancels.
--   * For a second employee with an active signature, issuing a resignation cancels the
--     signature with reason 'separation' and cancelled_on = the separation date.
--   * DELETE on hr.authorised_signatures fails with 42501 (nothing is deleted).
-- Needs the seeds (sequence authorised_signature_no) and migration 023.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't201_signature';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_third   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_ea      uuid;
  v_eb      uuid;
  v_id      uuid;
  v_sig_a   uuid;
  v_sig_a2  uuid;
  v_sig_b   uuid;
  v_sep     uuid;
  v_row     record;
  r         record;
  v_state   text;
  v_msg     text;
  v_cons    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't201_signature failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T201-HO', 'T201 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T201-DV', 'T201 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T201-ZN', 'T201 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T201-BR', 'T201 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: employee_records and service_events view/create/edit/approve.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t201_maker', 'T201 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve)
  SELECT v_role, res.id, true, true, true, true
    FROM hr.resources res WHERE res.resource_code IN ('employee_records', 'service_events');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t201_maker', 'T201 Maker', '$argon2id$t201m') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');
  -- Third user: employee_records view/approve.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t201_third', 'T201 Third') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_approve)
  SELECT v_role, res.id, true, true FROM hr.resources res WHERE res.resource_code = 'employee_records';
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t201_third', 'T201 Third', '$argon2id$t201t') RETURNING id INTO v_third;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_third, v_role, 'all_offices');

  -- Employees A and B, both employed.
  FOR r IN SELECT * FROM (VALUES ('A', 1), ('B', 2)) AS t (tag, n) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T201-' || r.tag, '201' || r.n, '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2010-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF r.tag = 'A' THEN v_ea := v_id; ELSE v_eb := v_id; END IF;
  END LOOP;

  -- Draft by the maker: number format.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.authorised_signatures (employee_id, valid_from) VALUES (v_ea, '2026-01-01') RETURNING id INTO v_sig_a;
  SELECT * INTO v_row FROM hr.authorised_signatures WHERE id = v_sig_a;
  IF v_row.signature_no !~ '^S-[0-9]{5}$' OR v_row.status <> 'draft' THEN
    RAISE EXCEPTION 't201_signature failed: new signature has number % and status %, expected S-NNNNN and draft',
      v_row.signature_no, v_row.status;
  END IF;

  -- The maker cannot issue it.
  v_state := NULL;
  BEGIN
    UPDATE hr.authorised_signatures SET status = 'active' WHERE id = v_sig_a;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't201_signature failed: the maker issued their own signature';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%creator cannot approve%' THEN
    RAISE EXCEPTION 't201_signature failed: maker issue expected 23514 "creator cannot approve", got %: %', v_state, v_msg;
  END IF;

  -- A checker issues it.
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.authorised_signatures SET status = 'active' WHERE id = v_sig_a;
  SELECT * INTO v_row FROM hr.authorised_signatures WHERE id = v_sig_a;
  IF v_row.status <> 'active' OR v_row.issued_by IS DISTINCT FROM v_sa OR v_row.issued_at IS NULL THEN
    RAISE EXCEPTION 't201_signature failed: after issue status % issued_by % issued_at %', v_row.status,
      v_row.issued_by, v_row.issued_at;
  END IF;

  -- A second active signature for A fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.authorised_signatures (employee_id, valid_from) VALUES (v_ea, '2026-02-01') RETURNING id INTO v_sig_a2;
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.authorised_signatures SET status = 'active' WHERE id = v_sig_a2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT, v_cons = CONSTRAINT_NAME;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't201_signature failed: a second active signature was allowed for one employee';
  ELSIF v_state <> '23505' OR v_cons IS DISTINCT FROM 'authorised_signatures_one_active_uq' THEN
    RAISE EXCEPTION 't201_signature failed: second active expected 23505 on authorised_signatures_one_active_uq, got % on %: %',
      v_state, v_cons, v_msg;
  END IF;

  -- Cancel without a reason fails.
  PERFORM set_config('app.user_id', v_third::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.authorised_signatures SET status = 'cancelled', cancelled_on = '2026-11-01' WHERE id = v_sig_a;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't201_signature failed: an active signature was cancelled without a reason';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%cancel_reason%' THEN
    RAISE EXCEPTION 't201_signature failed: cancel without reason expected 23514 "cancel_reason", got %: %', v_state, v_msg;
  END IF;

  -- The issuer cannot cancel.
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.authorised_signatures SET status = 'cancelled', cancelled_on = '2026-11-01',
                                        cancel_reason = 'T201 signature card lost'
     WHERE id = v_sig_a;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't201_signature failed: the issuer cancelled the signature they issued';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%issuer cannot cancel%' THEN
    RAISE EXCEPTION 't201_signature failed: issuer cancel expected 23514 "issuer cannot cancel", got %: %', v_state, v_msg;
  END IF;

  -- A third user cancels.
  PERFORM set_config('app.user_id', v_third::text, true);
  UPDATE hr.authorised_signatures SET status = 'cancelled', cancelled_on = '2026-11-01',
                                      cancel_reason = 'T201 signature card lost'
   WHERE id = v_sig_a;
  SELECT * INTO v_row FROM hr.authorised_signatures WHERE id = v_sig_a;
  IF v_row.status <> 'cancelled' OR v_row.cancelled_by IS DISTINCT FROM v_third THEN
    RAISE EXCEPTION 't201_signature failed: after cancel status % cancelled_by %, expected cancelled by the third user',
      v_row.status, v_row.cancelled_by;
  END IF;

  -- Separation cancels B's active signature.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.authorised_signatures (employee_id, valid_from) VALUES (v_eb, '2026-01-01') RETURNING id INTO v_sig_b;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.authorised_signatures SET status = 'active' WHERE id = v_sig_b;
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, reason)
  VALUES ('2026-10-15', v_eb, 'resigned', '2026-10-31', 'T201 resignation') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
  SELECT * INTO v_row FROM hr.authorised_signatures WHERE id = v_sig_b;
  IF v_row.status <> 'cancelled' OR v_row.cancel_reason IS DISTINCT FROM 'separation'
     OR v_row.cancelled_on IS DISTINCT FROM DATE '2026-10-31' THEN
    RAISE EXCEPTION 't201_signature failed: after the separation B''s signature is % (reason %, on %), expected cancelled, separation, 2026-10-31',
      v_row.status, v_row.cancel_reason, v_row.cancelled_on;
  END IF;

  -- Nothing is deleted.
  v_state := NULL;
  BEGIN
    DELETE FROM hr.authorised_signatures WHERE id = v_sig_a2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't201_signature failed: DELETE on hr.authorised_signatures was allowed';
  ELSIF v_state <> '42501' THEN
    RAISE EXCEPTION 't201_signature failed: DELETE expected 42501, got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't201_signature failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't201_signature failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t201_signature
