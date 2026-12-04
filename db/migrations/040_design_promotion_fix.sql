-- 040_design_promotion_fix.sql  (design conformance, follow-up of 039)
-- Run as rakub_owner (via db/tools/migrate.ps1).
--
-- A new promotion cycle must start as draft, and a decision can be recorded only while the
-- cycle is open: hr.add_design_promotion_candidate now opens the cycle after adding the
-- employee and then records the decision.

BEGIN;

CREATE OR REPLACE FUNCTION hr.add_design_promotion_candidate(p_employee_id uuid, p_month smallint, p_year smallint,
                                                  p_to_designation_id uuid, p_result text, p_remarks text)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_from   uuid;
  v_since  date;
  v_cycle  uuid;
  v_elig   date;
  v_id     uuid;
BEGIN
  IF p_month NOT IN (6, 12) THEN
    RAISE EXCEPTION 'Promotion Cycle must be June or December' USING ERRCODE = 'check_violation';
  END IF;
  SELECT p.designation_id INTO v_from FROM hr.employee_postings p
   WHERE p.employee_id = p_employee_id AND p.effective_from <= current_date
     AND (p.effective_to IS NULL OR current_date < p.effective_to);
  IF v_from IS NULL THEN
    RAISE EXCEPTION 'The employee has no current designation' USING ERRCODE = 'check_violation';
  END IF;
  IF p_to_designation_id IS NULL THEN
    RAISE EXCEPTION 'Proposed Designation is required' USING ERRCODE = 'not_null_violation';
  END IF;
  SELECT min(p.effective_from) INTO v_since FROM hr.employee_postings p
   WHERE p.employee_id = p_employee_id AND p.designation_id = v_from;
  v_elig := (make_date(p_year, p_month, 1) + interval '1 month' - interval '1 day')::date;

  SELECT c.id INTO v_cycle FROM hr.promotion_cycles c
   WHERE c.cycle_year = p_year AND c.cycle_month = p_month
     AND c.from_designation_id = v_from AND c.to_designation_id = p_to_designation_id
     AND c.status IN ('draft', 'open');
  IF v_cycle IS NULL THEN
    INSERT INTO hr.promotion_cycles (cycle_code, cycle_year, cycle_month, from_designation_id, to_designation_id,
                                     eligibility_date, min_years_in_designation, vacancies_count, status)
    SELECT p_year || '-' || CASE p_month WHEN 6 THEN 'JUN' ELSE 'DEC' END || '-' || upper(d.short_name),
           p_year, p_month, v_from, p_to_designation_id, v_elig, 0, 0, 'draft'
      FROM hr.designations d WHERE d.id = p_to_designation_id
    RETURNING id INTO v_cycle;
  END IF;

  INSERT INTO hr.promotion_candidates (cycle_id, employee_id, designation_since, years_in_designation_x100,
                                       seniority_rank, result, remarks)
  VALUES (v_cycle, p_employee_id, coalesce(v_since, current_date),
          greatest(0, ((v_elig - coalesce(v_since, current_date)) * 100 / 365))::integer,
          (SELECT coalesce(max(x.seniority_rank), 0) + 1 FROM hr.promotion_candidates x WHERE x.cycle_id = v_cycle),
          'pending', p_remarks)
  RETURNING id INTO v_id;
  -- Decisions are recorded while the cycle is open (hr.check_promotion_candidate).
  UPDATE hr.promotion_cycles SET status = 'open' WHERE id = v_cycle AND status = 'draft';
  IF coalesce(p_result, 'pending') <> 'pending' THEN
    UPDATE hr.promotion_candidates SET result = p_result WHERE id = v_id;
  END IF;
  RETURN v_id;
END
$$;

SELECT hr.assert_rls_conventions();

COMMIT;
