-- t156_advance_calc: basic Tk 54,410 (a test pay scale with a single 5441000-poisha
-- step, since Tk 54,410 is not a step of the current scale) and balance Tk 22,60,361
-- (226036100 poisha):
--   refundable      = least(3 x 5441000, 226036100 x 50%) = 16323000
--   medical / house = 226036100 x 80%                     = 180828880
-- A lien of Tk 1,00,000 (10000000) lowers available to 216036100:
--   medical / house = 172828880 (lower)
--   refundable      = least(16323000, 108018050) = 16323000 (unchanged: 3 x basic is
--                     still the smaller figure; the spec's "lowers both" would need a
--                     lien above Tk 1,93,25,810)
-- A second open refundable advance fails (23514 "open refundable advance"); approving
-- above the eligible amount fails (23514 "above the eligible amount").
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't156_advance_calc';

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
  v_emp     uuid;
  v_scale   uuid;
  v_grade   uuid;
  v_fix     uuid;
  v_acc     uuid;
  v_a1      uuid;
  v_a2      uuid;
  v_a3      uuid;
  v_ref     bigint;
  v_med     bigint;
  v_status  text;
  v_state   text;
  v_msg     text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't156_advance_calc failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T156-HO', 'T156 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T156-DV', 'T156 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T156-ZN', 'T156 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T156-BR', 'T156 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  -- Maker: view/create/edit on provident_fund, view/create on pay_fixation, view on
  -- employee_records.
  INSERT INTO hr.roles (role_code, name_en) VALUES ('t156_maker', 'T156 Maker') RETURNING id INTO v_role;
  INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)
  SELECT v_role, r.id, true, r.resource_code <> 'employee_records', r.resource_code = 'provident_fund'
    FROM hr.resources r WHERE r.resource_code IN ('employee_records', 'provident_fund', 'pay_fixation');
  INSERT INTO hr.app_users (username, display_name, password_hash)
  VALUES ('t156_maker', 'T156 Maker', '$argon2id$t156') RETURNING id INTO v_maker;
  INSERT INTO hr.user_roles (user_id, role_id, scope_kind) VALUES (v_maker, v_role, 'all_offices');

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T156-1', '1561', '1980-01-01', 'ssc', 'male', '2005-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2005-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2005-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- Basic Tk 54,410.
  INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps, step_rounding_poisha)
  VALUES ('t156_scale', 'T156 Pay Scale', '2020-01-01', 500, 1000) RETURNING id INTO v_scale;
  INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)
  VALUES (v_scale, 1, 5441000, 5441000) RETURNING id INTO v_grade;
  PERFORM hr.generate_grade_steps(v_grade);
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind, effective_from)
  VALUES (v_emp, v_grade, 1, 5441000, 'initial', '2020-01-01') RETURNING id INTO v_fix;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pay_fixations SET status = 'issued' WHERE id = v_fix;

  -- Account with balance Tk 22,60,361.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)
  VALUES (v_emp, 'M', '2005-01-01', v_branch) RETURNING id INTO v_acc;
  PERFORM set_config('app.user_id', v_sa::text, true);
  INSERT INTO hr.pf_ledger (account_id, entry_date, entry_kind, entry_side, amount_poisha, remarks)
  VALUES (v_acc, '2026-01-01', 'opening', 'credit', 226036100, 'T156 opening');

  v_ref := hr.pf_advance_eligible(v_acc, 'refundable', current_date);
  v_med := hr.pf_advance_eligible(v_acc, 'refundable_medical_house', current_date);
  IF v_ref <> 16323000 OR v_med <> 180828880 THEN
    RAISE EXCEPTION 't156_advance_calc failed: refundable % medical/house %, expected 16323000 and 180828880', v_ref, v_med;
  END IF;

  -- A lien of Tk 1,00,000.
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_liens (account_id, amount_poisha, reason, marked_on)
  VALUES (v_acc, 10000000, 'T156 lien', '2026-02-01');
  v_ref := hr.pf_advance_eligible(v_acc, 'refundable', current_date);
  v_med := hr.pf_advance_eligible(v_acc, 'refundable_medical_house', current_date);
  IF v_med <> 172828880 THEN
    RAISE EXCEPTION 't156_advance_calc failed: medical/house after the lien is %, expected 172828880', v_med;
  END IF;
  IF v_ref <> 16323000 THEN
    RAISE EXCEPTION 't156_advance_calc failed: refundable after the lien is %, expected 16323000 (3 x basic still smaller)', v_ref;
  END IF;

  -- First refundable advance approved; a second one cannot be approved.
  INSERT INTO hr.pf_advances (account_id, advance_kind, applied_on, purpose, requested_poisha,
                              approved_poisha, installments)
  VALUES (v_acc, 'refundable', '2026-03-01', 'T156 first', 1000000, 1000000, 10) RETURNING id INTO v_a1;
  INSERT INTO hr.pf_advances (account_id, advance_kind, applied_on, purpose, requested_poisha,
                              approved_poisha, installments)
  VALUES (v_acc, 'refundable', '2026-03-02', 'T156 second', 1000000, 1000000, 10) RETURNING id INTO v_a2;
  PERFORM set_config('app.user_id', v_sa::text, true);
  UPDATE hr.pf_advances SET status = 'approved' WHERE id = v_a1;
  SELECT status INTO v_status FROM hr.pf_advances WHERE id = v_a1;
  IF v_status <> 'approved' THEN
    RAISE EXCEPTION 't156_advance_calc failed: the first refundable advance is %, expected approved', v_status;
  END IF;
  v_state := NULL;
  BEGIN
    UPDATE hr.pf_advances SET status = 'approved' WHERE id = v_a2;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't156_advance_calc failed: a second open refundable advance was approved';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%open refundable advance%' THEN
    RAISE EXCEPTION 't156_advance_calc failed: second refundable expected 23514 "open refundable advance", got %: %',
      v_state, v_msg;
  END IF;

  -- Approving above the eligible amount (non_refundable: 80% of available = 172828880).
  PERFORM set_config('app.user_id', v_maker::text, true);
  INSERT INTO hr.pf_advances (account_id, advance_kind, applied_on, purpose, requested_poisha, approved_poisha)
  VALUES (v_acc, 'non_refundable', '2026-03-03', 'T156 too much', 200000000, 180000000) RETURNING id INTO v_a3;
  PERFORM set_config('app.user_id', v_sa::text, true);
  v_state := NULL;
  BEGIN
    UPDATE hr.pf_advances SET status = 'approved' WHERE id = v_a3;
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't156_advance_calc failed: an advance above the eligible amount was approved';
  ELSIF v_state <> '23514' OR v_msg NOT LIKE '%above the eligible amount%' THEN
    RAISE EXCEPTION 't156_advance_calc failed: above eligible expected 23514 "above the eligible amount", got %: %',
      v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't156_advance_calc failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't156_advance_calc failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t156_advance_calc
