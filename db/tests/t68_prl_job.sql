-- t68_prl_job: for an employee born 1966-01-10 (PRL start 2025-01-10, retirement
-- 2026-01-09): apply_prl_and_retirement on 2025-01-10 sets 'prl'; on 2026-01-10 it
-- creates an issued 'retired' separation effective 2026-01-10 (created and issued by
-- superadmin); running it again for 2026-01-10 returns 0 rows.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't68_prl_job';

DO $$
DECLARE
  v_sa     uuid;
  v_dist   uuid;
  v_ho     uuid;
  v_div    uuid;
  v_zone   uuid;
  v_branch uuid;
  v_emp    uuid;
  v_action text;
  v_count  int;
  v_sep    hr.separations%ROWTYPE;
  v_status text;
  v_state  text;
  v_msg    text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't68_prl_job failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  SELECT id INTO v_dist FROM hr.geo_districts ORDER BY code LIMIT 1;
  SELECT id INTO v_ho FROM hr.offices WHERE office_level = 'head_office' AND is_active;
  IF v_ho IS NULL THEN
    INSERT INTO hr.offices (office_code, name_en, office_level)
    VALUES ('T68-HO', 'T68 Head Office', 'head_office') RETURNING id INTO v_ho;
  END IF;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T68-DV', 'T68 Division', 'division', v_ho, v_dist) RETURNING id INTO v_div;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T68-ZN', 'T68 Zone', 'zone', v_div, v_dist) RETURNING id INTO v_zone;
  INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)
  VALUES ('T68-BR', 'T68 Branch', 'branch', v_zone, v_dist) RETURNING id INTO v_branch;

  INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,
                            joining_date, appointed_office_id)
  VALUES ('T68-1', '6801', '1966-01-10', 'ssc', 'male', '1990-01-01', v_branch) RETURNING id INTO v_emp;
  INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source, effective_from)
  SELECT v_emp, v_branch, d.id, p.id, 'appointment', '1990-01-01'
    FROM hr.designations d, hr.posts p WHERE d.desig_code = 'po' AND p.post_code = 'manager';
  INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)
  SELECT v_emp, s.id, '1990-01-01' FROM hr.employment_statuses s WHERE s.status_code = 'employed';

  -- 2025-01-10: PRL.
  SELECT count(*), max(j.action) INTO v_count, v_action
    FROM hr.apply_prl_and_retirement('2025-01-10') j WHERE j.employee_id = v_emp;
  IF v_count <> 1 OR v_action IS DISTINCT FROM 'prl' THEN
    RAISE EXCEPTION 't68_prl_job failed: run on 2025-01-10 gave % row(s) with action %, expected 1 prl', v_count, v_action;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM hr.employee_status_history sh
                   JOIN hr.employment_statuses st ON st.id = sh.status_id
                  WHERE sh.employee_id = v_emp AND st.status_code = 'prl'
                    AND sh.effective_from = '2025-01-10') THEN
    RAISE EXCEPTION 't68_prl_job failed: no prl status row from 2025-01-10';
  END IF;

  -- 2026-01-10: retirement.
  SELECT count(*), max(j.action) INTO v_count, v_action
    FROM hr.apply_prl_and_retirement('2026-01-10') j WHERE j.employee_id = v_emp;
  IF v_count <> 1 OR v_action IS DISTINCT FROM 'retired' THEN
    RAISE EXCEPTION 't68_prl_job failed: run on 2026-01-10 gave % row(s) with action %, expected 1 retired', v_count, v_action;
  END IF;
  SELECT * INTO v_sep FROM hr.separations WHERE employee_id = v_emp;
  IF v_sep.status IS DISTINCT FROM 'issued' OR v_sep.separation_kind IS DISTINCT FROM 'retired'
     OR v_sep.effective_date IS DISTINCT FROM date '2026-01-10' THEN
    RAISE EXCEPTION 't68_prl_job failed: separation is % % effective %, expected issued retired 2026-01-10',
      v_sep.status, v_sep.separation_kind, v_sep.effective_date;
  END IF;
  IF v_sep.created_by IS DISTINCT FROM v_sa OR v_sep.issued_by IS DISTINCT FROM v_sa THEN
    RAISE EXCEPTION 't68_prl_job failed: the retirement separation was not created and issued by superadmin';
  END IF;
  SELECT st.status_code INTO v_status
    FROM hr.employees e JOIN hr.employment_statuses st ON st.id = e.current_status_id WHERE e.id = v_emp;
  IF v_status IS DISTINCT FROM 'retired' THEN
    RAISE EXCEPTION 't68_prl_job failed: status after retirement is %, expected retired', v_status;
  END IF;

  -- Running again for the same date returns no rows.
  SELECT count(*) INTO v_count FROM hr.apply_prl_and_retirement('2026-01-10');
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't68_prl_job failed: a second run for 2026-01-10 returned % row(s), expected 0', v_count;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't68_prl_job failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't68_prl_job failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t68_prl_job
