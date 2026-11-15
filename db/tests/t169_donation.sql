-- t169_donation: a monthly death donation (test scheme, Tk 3,000 a month) for an employee
-- who died on 2025-12-15, January to March 2026: generating January, February and March
-- adds one row each, and generating all three again adds none (3 rows in total); paying
-- the first two leaves the application 'approved', paying the third closes it, and the
-- fund ledger has three 'payment' debits of 300000. A one-time death donation for a
-- living employee fails (23514 "is for a deceased employee").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't169_donation';

DO $$
DECLARE
  v_sa       uuid;
  v_maker    uuid;
  v_role     uuid;
  v_dist     uuid;
  v_ho       uuid;
  v_div      uuid;
  v_zone     uuid;
  v_branch   uuid;
  v_dead     uuid;
  v_alive    uuid;
  v_id       uuid;
  v_sep      uuid;
  v_monthly  uuid;
  v_onetime  uuid;
  v_app      uuid;
  v_month    date;
  v_added    integer;
  v_count    integer;
  v_status   text;
  r          record;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't169_donation failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T169-HO', 'T169 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T169-DV', 'T169 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T169-ZN', 'T169 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T169-BR', 'T169 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: view/create/edit on welfare_fund, view/create on service_events, view on
  -- employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t169_maker', 'T169 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records', r2.resource_code = 'welfare_fund'
    FROM hr.resources r2 WHERE r2.resource_code IN ('employee_records', 'welfare_fund', 'service_events');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t169_maker', 'T169 Maker', '$argon2id$t169') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  FOR r IN SELECT * FROM (VALUES (1), (2)) AS t (n) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T169-' || r.n, '169' || r.n, '1975-01-01', 'ssc', 'male', '2000-01-01', v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2000-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2000-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF r.n = 1 THEN v_dead := v_id; ELSE v_alive := v_id; END IF;
  END LOOP;

  -- Test schemes (codes containing 'death').
  INSERT INTO hr.welfare_schemes (scheme_code, name_en, scheme_kind, amount_poisha, max_months)
  VALUES ('t169_monthly_death', 'T169 Monthly death donation', 'monthly_donation', 300000, 60) RETURNING id INTO v_monthly;
  INSERT INTO hr.welfare_schemes (scheme_code, name_en, scheme_kind, amount_poisha)
  VALUES ('t169_one_time_death', 'T169 One-time death donation', 'one_time_donation', 10000000) RETURNING id INTO v_onetime;

  -- Employee 1 dies on 2025-12-15.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, date_of_death, reason)
  VALUES ('2025-12-20', v_dead, 'deceased', '2025-12-15', '2025-12-15', 'T169 death') RETURNING id INTO v_sep;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;

  -- Monthly donation January - March 2026, approved by a second user.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.welfare_applications (employee_id, scheme_id, beneficiary_name, beneficiary_relation,
                                       event_date, amount_poisha, month_from, month_to)
  VALUES (v_dead, v_monthly, 'T169 Spouse', 'spouse', '2025-12-15', 300000, '2026-01-01', '2026-03-01')
  RETURNING id INTO v_app;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.welfare_applications SET status = 'approved' WHERE id = v_app;

  -- Generate each month twice: 3 rows only.
  PERFORM set_config('app.user_id', v_maker::text, true);
  FOREACH v_month IN ARRAY ARRAY[DATE '2026-01-01', DATE '2026-02-01', DATE '2026-03-01'] LOOP
    PERFORM hr.generate_welfare_monthly(v_month);
  END LOOP;
  v_added := 0;
  FOREACH v_month IN ARRAY ARRAY[DATE '2026-01-01', DATE '2026-02-01', DATE '2026-03-01'] LOOP
    v_added := v_added + hr.generate_welfare_monthly(v_month);
  END LOOP;
  SELECT count(*) INTO v_count FROM hr.welfare_monthly_payments m WHERE m.application_id = v_app;
  IF v_count <> 3 OR v_added <> 0 THEN
    RAISE EXCEPTION 't169_donation failed: % monthly rows after generating twice (second pass added %), expected 3 and 0',
      v_count, v_added;
  END IF;

  -- Pay all three; the third payment closes the application.
  FOREACH v_month IN ARRAY ARRAY[DATE '2026-01-01', DATE '2026-02-01', DATE '2026-03-01'] LOOP
    SELECT status INTO v_status FROM hr.welfare_applications WHERE id = v_app;
    IF v_status <> 'approved' THEN
      RAISE EXCEPTION 't169_donation failed: the application is % before month % is paid, expected approved',
        v_status, v_month;
    END IF;
    UPDATE hr.welfare_monthly_payments
       SET paid_on = v_month + 9, payment_ref = 'T169-' || to_char(v_month, 'YYYYMM')
     WHERE application_id = v_app AND pay_month = v_month;
  END LOOP;
  SELECT status INTO v_status FROM hr.welfare_applications WHERE id = v_app;
  IF v_status <> 'closed' THEN
    RAISE EXCEPTION 't169_donation failed: the application is % after all months are paid, expected closed', v_status;
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT count(*) INTO v_count
    FROM hr.welfare_fund_ledger l
   WHERE l.application_id = v_app AND l.entry_kind = 'payment' AND l.entry_side = 'debit' AND l.amount_poisha = 300000;
  IF v_count <> 3 THEN
    RAISE EXCEPTION 't169_donation failed: % fund ledger debits for the donation, expected 3', v_count;
  END IF;

  -- A death donation for a living employee fails.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_state := NULL;
  BEGIN
    INSERT INTO hr.welfare_applications (employee_id, scheme_id, beneficiary_name, beneficiary_relation,
                                         event_date, amount_poisha)
    VALUES (v_alive, v_onetime, 'T169 Other Spouse', 'spouse', '2026-10-01', 10000000);
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't169_donation failed: a death donation for a living employee was accepted';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%is for a deceased employee%' THEN
    RAISE EXCEPTION 't169_donation failed: living employee expected 23514 "is for a deceased employee", got %: %',
      v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't169_donation failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't169_donation failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t169_donation
