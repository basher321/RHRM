-- 042_design_funds.sql  (design conformance: Provident Fund, PF advance / grant,
-- Superannuation, Welfare screens of HRMS_TECHNICAL.html; spec Annex-II 15-19)
-- Run as rakub_owner (via db/tools/migrate.ps1).

BEGIN;

-- =====================================================================================
-- Employee PF Chart: one row per member as in the design (spec 15 b: Advance against PF,
-- Comments). The office's chart of the half-year is found or opened on save.
-- =====================================================================================

ALTER TABLE hr.pf_chart_lines
  ADD COLUMN advance_poisha BIGINT NOT NULL DEFAULT 0 CHECK (advance_poisha >= 0),
  ADD COLUMN comments TEXT NULL;

-- p_period: 'JD' (Jul to Dec) or 'JJ' (Jan to Jun) of the latest such half-year.
CREATE FUNCTION hr.add_design_pf_chart_line(p_account_id uuid, p_period text, p_basic_poisha bigint,
                                            p_rate_bps integer, p_current_poisha bigint, p_arrear_poisha bigint,
                                            p_advance_poisha bigint, p_recovery_poisha bigint, p_comments text)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_year   integer := extract(year FROM current_date)::int;
  v_month  integer := extract(month FROM current_date)::int;
  v_half   text;
  v_office uuid;
  v_chart  uuid;
  v_id     uuid;
BEGIN
  IF p_period NOT IN ('JD', 'JJ') THEN
    RAISE EXCEPTION 'Period must be Jul to Dec or Jan to Jun' USING ERRCODE = 'check_violation';
  END IF;
  v_half := CASE WHEN p_period = 'JD' THEN (CASE WHEN v_month >= 7 THEN v_year ELSE v_year - 1 END)::text || '-JD'
                 ELSE v_year::text || '-JJ' END;
  SELECT p.office_id INTO v_office
    FROM hr.pf_accounts a JOIN hr.employee_postings p ON p.employee_id = a.employee_id
   WHERE a.id = p_account_id AND p.effective_from <= current_date
     AND (p.effective_to IS NULL OR current_date < p.effective_to);
  IF v_office IS NULL THEN
    RAISE EXCEPTION 'The member has no current place of posting' USING ERRCODE = 'check_violation';
  END IF;
  SELECT c.id INTO v_chart FROM hr.pf_charts c
   WHERE c.office_id = v_office AND c.half_key = v_half AND c.status IN ('draft', 'returned');
  IF v_chart IS NULL THEN
    INSERT INTO hr.pf_charts (office_id, half_key) VALUES (v_office, v_half) RETURNING id INTO v_chart;
  END IF;
  INSERT INTO hr.pf_chart_lines (chart_id, account_id, months, basic_poisha, rate_bps, current_poisha, arrear_poisha,
                                 advance_poisha, advance_recovery_poisha, comments)
  VALUES (v_chart, p_account_id, 6, p_basic_poisha, p_rate_bps,
          coalesce(p_current_poisha, (p_basic_poisha * p_rate_bps / 10000) * 6),
          coalesce(p_arrear_poisha, 0), coalesce(p_advance_poisha, 0), coalesce(p_recovery_poisha, 0), p_comments)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Submit / post / return from a member row act on its chart.
CREATE FUNCTION hr.pf_chart_line_step(p_line_id uuid, p_status text, p_note text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  UPDATE hr.pf_charts c
     SET status = p_status,
         return_note = CASE WHEN p_status = 'returned' THEN p_note ELSE c.return_note END
   WHERE c.id = (SELECT l.chart_id FROM hr.pf_chart_lines l WHERE l.id = p_line_id);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'PF chart line % not found or not permitted', p_line_id USING ERRCODE = 'insufficient_privilege';
  END IF;
END
$$;

-- =====================================================================================
-- Final PF Grant (design): paying branch and comments
-- =====================================================================================

ALTER TABLE hr.pf_final_settlements
  ADD COLUMN paying_office_id uuid NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  ADD COLUMN comments TEXT NULL;
CREATE INDEX pf_final_settlements_paying_office_id_idx ON hr.pf_final_settlements (paying_office_id);

CREATE FUNCTION hr.add_design_pf_grant(p_account_id uuid, p_grant_date date, p_paying_office_id uuid, p_comments text)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_id uuid;
BEGIN
  v_id := hr.propose_pf_final_settlement(p_account_id, coalesce(p_grant_date, current_date));
  UPDATE hr.pf_final_settlements SET paying_office_id = p_paying_office_id, comments = p_comments WHERE id = v_id;
  RETURN v_id;
END
$$;

-- =====================================================================================
-- Superannuation (design): the despatch no. is entered with the case
-- =====================================================================================

CREATE FUNCTION hr.add_design_retirement_case(p_employee_id uuid, p_paying_office_id uuid, p_despatch_no text,
                                              p_letter text, p_pension_kind text DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_id uuid;
BEGIN
  v_id := hr.propose_retirement_case(p_employee_id,
                                     CASE WHEN p_pension_kind = 'family' THEN 'death_in_service' ELSE 'retirement' END,
                                     p_paying_office_id);
  IF p_letter = 'pension' THEN
    UPDATE hr.retirement_cases SET pension_despatch_no = p_despatch_no, pension_despatch_date = current_date
     WHERE id = v_id;
  ELSE
    UPDATE hr.retirement_cases SET gratuity_despatch_no = p_despatch_no, gratuity_despatch_date = current_date
     WHERE id = v_id;
  END IF;
  RETURN v_id;
END
$$;

CREATE FUNCTION hr.add_design_leave_encashment(p_employee_id uuid, p_despatch_no text)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_id uuid;
BEGIN
  v_id := hr.propose_leave_encashment(p_employee_id, current_date);
  IF p_despatch_no IS NOT NULL THEN
    UPDATE hr.leave_encashments SET despatch_no = p_despatch_no, despatch_date = current_date WHERE id = v_id;
  END IF;
  RETURN v_id;
END
$$;

-- =====================================================================================
-- Welfare (design): comments
-- =====================================================================================

ALTER TABLE hr.welfare_applications ADD COLUMN comments TEXT NULL;

GRANT EXECUTE ON FUNCTION hr.add_design_pf_chart_line(uuid, text, bigint, integer, bigint, bigint, bigint, bigint, text)
  TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.pf_chart_line_step(uuid, text, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.add_design_pf_grant(uuid, date, uuid, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.add_design_retirement_case(uuid, uuid, text, text, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.add_design_leave_encashment(uuid, text) TO rakub_app;

SELECT hr.assert_rls_conventions();

COMMIT;
