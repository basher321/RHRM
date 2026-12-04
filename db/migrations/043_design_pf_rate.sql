-- 043_design_pf_rate.sql  (design conformance, follow-up of 042)
-- Run as rakub_owner (via db/tools/migrate.ps1).
--
-- A PF chart line must carry the account's contribution rate of the half-year. The design's
-- Employee PF Chart row asks for "PF Contribution %": for an account without any rate yet,
-- that rate is recorded from the half-year's start; otherwise the account's rate is used
-- when the row gives none (a different rate is refused by hr.check_pf_chart_line).

BEGIN;

CREATE OR REPLACE FUNCTION hr.add_design_pf_chart_line(p_account_id uuid, p_period text, p_basic_poisha bigint,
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
  v_start  date;
  v_rate   integer;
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
  -- The account's contribution rate of the half-year: the first rate is recorded from the
  -- row (the design enters PF Contribution % here); later ones change through the rates.
  v_start := lower(hr.pf_half_range(v_half));
  SELECT r.rate_bps INTO v_rate FROM hr.pf_contribution_rates r
   WHERE r.account_id = p_account_id AND r.effective_from <= v_start
     AND (r.effective_to IS NULL OR v_start < r.effective_to);
  IF v_rate IS NULL AND NOT EXISTS (SELECT 1 FROM hr.pf_contribution_rates r WHERE r.account_id = p_account_id) THEN
    IF p_rate_bps IS NULL THEN
      RAISE EXCEPTION 'PF Contribution %% is required' USING ERRCODE = 'not_null_violation';
    END IF;
    INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from) VALUES (p_account_id, p_rate_bps, v_start);
    v_rate := p_rate_bps;
  END IF;
  p_rate_bps := coalesce(p_rate_bps, v_rate);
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

SELECT hr.assert_rls_conventions();

COMMIT;
