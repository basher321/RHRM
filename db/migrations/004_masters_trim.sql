-- 004_masters_trim.sql
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Brings the step-03 masters back to the approved plan by removing objects that
-- 003_masters added beyond specs/03 Contract. No table or data is dropped.
--   * code-rename guard: 7 triggers trg_code_permanent and hr.prevent_code_change();
--   * designations.rank_order: DEFERRABLE unique becomes a plain UNIQUE;
--   * pay_scales: CHECK effective_to > effective_from;
--   * leave_types: CHECK > 0 on max_balance_days, max_days_per_spell, max_times_in_service;
--   * hr.generate_grade_steps: bps = 0 guard and 100-step cap removed.

BEGIN;

-- Code-rename guard -------------------------------------------------------------------

DROP TRIGGER trg_code_permanent ON hr.pay_scales;
DROP TRIGGER trg_code_permanent ON hr.designations;
DROP TRIGGER trg_code_permanent ON hr.posts;
DROP TRIGGER trg_code_permanent ON hr.employee_classes;
DROP TRIGGER trg_code_permanent ON hr.employment_statuses;
DROP TRIGGER trg_code_permanent ON hr.quota_types;
DROP TRIGGER trg_code_permanent ON hr.religions;
DROP TRIGGER trg_code_permanent ON hr.leave_types;
DROP FUNCTION hr.prevent_code_change();

-- Constraints -------------------------------------------------------------------------

ALTER TABLE hr.designations DROP CONSTRAINT designations_rank_order_uq;
ALTER TABLE hr.designations ADD CONSTRAINT designations_rank_order_key UNIQUE (rank_order);

ALTER TABLE hr.pay_scales DROP CONSTRAINT pay_scales_effective_range_ck;

ALTER TABLE hr.leave_types DROP CONSTRAINT leave_types_max_balance_days_check;
ALTER TABLE hr.leave_types DROP CONSTRAINT leave_types_max_days_per_spell_check;
ALTER TABLE hr.leave_types DROP CONSTRAINT leave_types_max_times_in_service_check;

-- Step generation ---------------------------------------------------------------------
-- step 1 = start basic; step n+1 = ceil(step n x (10000 + bps) / (10000 x R)) x R,
-- where R = step_rounding_poisha; the step that reaches or passes max basic is capped
-- at max basic and is the last. BIGINT arithmetic only. CREATE OR REPLACE keeps the
-- existing EXECUTE grant to rakub_app.

CREATE OR REPLACE FUNCTION hr.generate_grade_steps(p_pay_grade_id uuid) RETURNS INTEGER
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_grade_no smallint;
  v_start    bigint;
  v_max      bigint;
  v_bps      bigint;
  v_round    bigint;
  v_basic    bigint;
  v_next     bigint;
  v_step     int := 1;
BEGIN
  -- Lock the grade so two concurrent calls cannot both generate steps.
  SELECT g.grade_no, g.start_basic_poisha, g.max_basic_poisha,
         s.annual_increment_bps, s.step_rounding_poisha
    INTO v_grade_no, v_start, v_max, v_bps, v_round
    FROM hr.pay_grades g
    JOIN hr.pay_scales s ON s.id = g.pay_scale_id
   WHERE g.id = p_pay_grade_id
     FOR UPDATE OF g;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pay grade % does not exist', p_pay_grade_id
      USING ERRCODE = 'no_data_found';
  END IF;

  IF EXISTS (SELECT 1 FROM hr.pay_grade_steps WHERE pay_grade_id = p_pay_grade_id) THEN
    RAISE EXCEPTION 'Pay grade % (grade %) already has steps; no steps were generated',
      p_pay_grade_id, v_grade_no
      USING ERRCODE = 'unique_violation';
  END IF;

  v_basic := v_start;
  INSERT INTO hr.pay_grade_steps (pay_grade_id, step_no, basic_poisha)
  VALUES (p_pay_grade_id, 1, v_basic);

  WHILE v_basic < v_max LOOP
    v_next := ((v_basic * (10000 + v_bps) + 10000 * v_round - 1) / (10000 * v_round)) * v_round;
    IF v_next > v_max THEN
      v_next := v_max;
    END IF;
    v_step := v_step + 1;
    INSERT INTO hr.pay_grade_steps (pay_grade_id, step_no, basic_poisha)
    VALUES (p_pay_grade_id, v_step, v_next);
    v_basic := v_next;
  END LOOP;

  RETURN v_step;
END
$$;

COMMIT;
