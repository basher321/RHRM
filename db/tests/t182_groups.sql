-- t182_groups: an officer (designation 'officer', category officer) is in payroll
-- 'officers'. hr.employee_components_on on 2026-11-30 returns every component of
-- officers_all (source 'group') and not T182_STAFF, a test component linked only to
-- staff_all; an individual addition T182_ADD (in no group) appears with source
-- 'employee'. With a third active payroll 't182_extra' that also covers 'officer',
-- hr.payroll_for raises 21000 'employee matches 2 payrolls'.
-- Needs the seed db/seed/021_payroll.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't182_groups';

DO $$
DECLARE
  v_sa        uuid;
  v_dist      uuid;
  v_ho        uuid;
  v_div       uuid;
  v_zone      uuid;
  v_branch    uuid;
  v_emp       uuid;
  v_officers  uuid;
  v_off_group uuid;
  v_staff_grp uuid;
  v_staff_c   uuid;
  v_add       uuid;
  v_got       uuid;
  v_count     integer;
  v_source    text;
  v_state     text;
  v_msg       text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't182_groups failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);
  SELECT id INTO v_officers  FROM hr.payrolls WHERE payroll_code = 'officers';
  SELECT id INTO v_off_group FROM hr.pay_groups WHERE group_code = 'officers_all';
  SELECT id INTO v_staff_grp FROM hr.pay_groups WHERE group_code = 'staff_all';
  IF v_officers IS NULL OR v_off_group IS NULL OR v_staff_grp IS NULL THEN
    RAISE EXCEPTION 't182_groups failed: payroll seed missing (run migrate.ps1 -Seed)';
  END IF;

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T182-HO', 'T182 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T182-DV', 'T182 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T182-ZN', 'T182 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T182-BR', 'T182 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T182-1', '1821', '1980-01-01', 'ssc', 'male', '2010-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '2010-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '2010-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';
  -- (No pay fixation: the seeded group rules have no grade condition.)

  -- The officer's payroll.
  v_got := hr.payroll_for(v_emp, '2026-11-30');
  IF v_got IS DISTINCT FROM v_officers THEN
    RAISE EXCEPTION 't182_groups failed: payroll_for returned %, expected the officers payroll', v_got;
  END IF;

  -- A component only in staff_all, and an individual addition in no group.
  INSERT INTO hr.pay_components (component_code, name_en, component_kind)
  VALUES ('T182_STAFF', 'T182 Staff only', 'earning') RETURNING id INTO v_staff_c;
  INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, fixed_poisha, processing_order)
  VALUES (v_staff_c, '2000-01-01', 'fixed', 2000, 20);
  INSERT INTO hr.pay_group_components (group_id, component_id) VALUES (v_staff_grp, v_staff_c);
  INSERT INTO hr.pay_components (component_code, name_en, component_kind)
  VALUES ('T182_ADD', 'T182 Special allowance', 'earning') RETURNING id INTO v_add;
  INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, fixed_poisha, processing_order)
  VALUES (v_add, '2000-01-01', 'fixed', 3000, 20);
  INSERT INTO hr.employee_pay_components (employee_id, component_id, effective_from, reason)
  VALUES (v_emp, v_add, '2026-01-01', 'T182 special allowance');

  -- Every active officers_all component is returned with source 'group'.
  SELECT count(*) INTO v_count
    FROM hr.pay_group_components gc
    JOIN hr.pay_components c ON c.id = gc.component_id AND c.is_active
   WHERE gc.group_id = v_off_group
     AND NOT EXISTS (SELECT 1 FROM hr.employee_components_on(v_emp, '2026-11-30') x
                      WHERE x.component_id = gc.component_id AND x.source = 'group');
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't182_groups failed: % officers_all component(s) missing from employee_components_on', v_count;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employee_components_on(v_emp, '2026-11-30') x
                  JOIN hr.pay_components c ON c.id = x.component_id WHERE c.component_code = 'BASIC') THEN
    RAISE EXCEPTION 't182_groups failed: BASIC is not among the officer''s components';
  END IF;
  SELECT count(*) INTO v_count FROM hr.employee_components_on(v_emp, '2026-11-30') x WHERE x.component_id = v_staff_c;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't182_groups failed: the officer gets the staff-only component T182_STAFF';
  END IF;
  SELECT x.source INTO v_source FROM hr.employee_components_on(v_emp, '2026-11-30') x WHERE x.component_id = v_add;
  IF v_source IS DISTINCT FROM 'employee' THEN
    RAISE EXCEPTION 't182_groups failed: the individual addition T182_ADD has source %, expected employee', v_source;
  END IF;

  -- A second payroll covering 'officer': payroll_for names 2.
  INSERT INTO hr.payrolls (payroll_code, name_en, staff_categories)
  VALUES ('t182_extra', 'T182 Extra payroll', ARRAY['officer']);
  v_state := NULL;
  BEGIN
    v_got := hr.payroll_for(v_emp, '2026-11-30');
  EXCEPTION WHEN OTHERS THEN
    GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  END;
  IF v_state IS NULL THEN
    RAISE EXCEPTION 't182_groups failed: payroll_for returned % for an employee matching two payrolls', v_got;
  ELSIF v_state <> '21000' OR v_msg NOT LIKE '%employee matches 2 payrolls%' THEN
    RAISE EXCEPTION 't182_groups failed: expected 21000 "employee matches 2 payrolls", got %: %', v_state, v_msg;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't182_groups failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't182_groups failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t182_groups
