-- t159_death: an employee who died on 2026-06-30 with a verified PF declaration (wife
-- 6000, son 4000) and balance 1000001: the settlement on 2026-06-30 (interest 0, no
-- advance, no liability) has reason 'death', payee_kind 'nominees', net 1000001 and two
-- payees 600001 (wife: 600000 rounded down plus the remainder 1) and 400000 (son), which
-- sum exactly to net. For a deceased employee with no verified PF nominee the proposal
-- fails (23514 "no verified PF nominee").
-- Needs step 17 (hr.observation_persons is read for liabilities).
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't159_death';

DO $$
DECLARE
  v_sa      uuid;
  v_maker   uuid;
  v_role    uuid;
  v_dist    uuid;
  v_ho      uuid;
  v_div     uuid;
  v_zone    uuid;
  v_branch  uuid;
  v_e3      uuid;
  v_e4      uuid;
  v_id      uuid;
  v_pf      uuid;
  v_decl    uuid;
  v_wife    uuid;
  v_son     uuid;
  v_acc3    uuid;
  v_acc4    uuid;
  v_sep     uuid;
  v_set     uuid;
  v_row     hr.pf_final_settlements%ROWTYPE;
  v_sum     bigint;
  v_count   integer;
  r         record;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't159_death failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T159-HO', 'T159 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T159-DV', 'T159 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T159-ZN', 'T159 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T159-BR', 'T159 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: view/create/edit on provident_fund and nominees, view/create on
  -- service_events, view on employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t159_maker', 'T159 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r2.id, true, r2.resource_code <> 'employee_records',
         r2.resource_code IN ('provident_fund', 'nominees')
    FROM hr.resources r2
   WHERE r2.resource_code IN ('employee_records', 'provident_fund', 'nominees', 'service_events');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t159_maker', 'T159 Maker', '$argon2id$t159') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  -- E3 (with nominees) and E4 (without), both employed since 2005.
  FOR r IN SELECT * FROM (VALUES (3), (4)) AS t (n) ORDER BY n LOOP
    INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                              joining_date, appointed_office_id)
    VALUES ('T159-' || r.n, '159' || r.n, '1975-01-01', 'ssc', 'male', '2005-01-01', v_branch) RETURNING id INTO v_id;
    INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)
    VALUES (v_id, 'T159 Employee ' || r.n, 'T159 Father', 'T159 Mother', '2005-01-01');
    INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
    SELECT v_id, v_branch, d.id, p.id, 'appointment', '2005-01-01'
      FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
    INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
    SELECT v_id, s.id, '2005-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
    IF r.n = 3 THEN v_e3 := v_id; ELSE v_e4 := v_id; END IF;
  END LOOP;

  -- E3's verified PF declaration from 2020-01-01: wife 6000 (first), son 4000.
  SELECT id INTO v_pf FROM hr.nominee_schemes WHERE scheme_code = 'pf';
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.nominee_declarations (employee_id, scheme_id, declaration_date, effective_from)
  VALUES (v_e3, v_pf, '2019-12-01', '2020-01-01') RETURNING id INTO v_decl;
  INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind, sort_order)
  VALUES (v_decl, 'T159 Wife', 'wife', '1978-01-01', 6000, 'nid', 1) RETURNING id INTO v_wife;
  INSERT INTO hr.nominees (declaration_id, name_en, relation, date_of_birth, share_bps, id_kind, sort_order)
  VALUES (v_decl, 'T159 Son', 'son', '2000-06-01', 4000, 'nid', 2) RETURNING id INTO v_son;
  UPDATE hr.nominee_declarations SET status = 'submitted' WHERE id = v_decl;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.nominee_declarations SET status = 'verified' WHERE id = v_decl;

  -- Accounts: E3 balance 1000001, E4 balance 500000.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_e3, 'D', '2005-01-01', v_branch) RETURNING id INTO v_acc3;
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_e4, 'D', '2005-01-01', v_branch) RETURNING id INTO v_acc4;
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
  VALUES (v_acc3, '2025-12-31', 'opening', 'credit', 1000001, 'T159 opening 3'),
         (v_acc4, '2025-12-31', 'opening', 'credit', 500000, 'T159 opening 4');

  -- Both die on 2026-06-30.
  FOR r IN SELECT * FROM (VALUES (v_e3), (v_e4)) AS t (emp) LOOP
    PERFORM set_config('app.user_id', v_maker::text, true);
    INSERT INTO hr.separations (order_date, employee_id, separation_kind, effective_date, date_of_death, reason)
    VALUES ('2026-07-05', r.emp, 'deceased', '2026-06-30', '2026-06-30', 'T159 death') RETURNING id INTO v_sep;
    PERFORM set_config('app.user_id', v_sa::text, true);
    UPDATE hr.separations SET status = 'issued' WHERE id = v_sep;
  END LOOP;

  -- E3: payees split 60/40 and sum exactly to net.
  PERFORM set_config('app.user_id', v_maker::text, true);
  v_set := hr.propose_pf_final_settlement(v_acc3, '2026-06-30');
  SELECT * INTO v_row FROM hr.pf_final_settlements WHERE id = v_set;
  IF v_row.reason <> 'death' OR v_row.payee_kind <> 'nominees' OR v_row.balance_poisha <> 1000001
     OR v_row.interest_to_date_poisha <> 0 OR v_row.net_payable_poisha <> 1000001 THEN
    RAISE EXCEPTION 't159_death failed: proposal reason % payee_kind % balance % interest % net %, expected death nominees 1000001 0 1000001',
      v_row.reason, v_row.payee_kind, v_row.balance_poisha, v_row.interest_to_date_poisha, v_row.net_payable_poisha;
  END IF;
  SELECT count(*), sum(p.amount_poisha) INTO v_count, v_sum
    FROM hr.pf_settlement_payees p WHERE p.settlement_id = v_set;
  IF v_count <> 2 OR v_sum <> v_row.net_payable_poisha THEN
    RAISE EXCEPTION 't159_death failed: % payees summing to %, expected 2 summing to %', v_count, v_sum,
      v_row.net_payable_poisha;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.pf_settlement_payees p
                  WHERE p.settlement_id = v_set AND p.nominee_id = v_wife
                    AND p.share_bps = 6000 AND p.amount_poisha = 600001 AND p.payee_name = 'T159 Wife')
     OR NOT EXISTS (SELECT 1 FROM hr.pf_settlement_payees p
                     WHERE p.settlement_id = v_set AND p.nominee_id = v_son
                       AND p.share_bps = 4000 AND p.amount_poisha = 400000 AND p.payee_name = 'T159 Son') THEN
    RAISE EXCEPTION 't159_death failed: payees are not wife 6000 / 600001 and son 4000 / 400000';
  END IF;

  -- E4: no verified PF nominee.
  v_state := NULL;
  BEGIN
    PERFORM hr.propose_pf_final_settlement(v_acc4, '2026-06-30');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't159_death failed: a death settlement without a verified PF nominee was proposed';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%no verified PF nominee%' THEN
    RAISE EXCEPTION 't159_death failed: no nominee expected 23514 "no verified PF nominee", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't159_death failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't159_death failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t159_death
