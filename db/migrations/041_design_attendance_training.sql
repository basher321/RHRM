-- 041_design_attendance_training.sql  (design conformance: Attendance, Leave, Training,
-- Medical screens of HRMS_TECHNICAL.html; spec Annex-II 9-13)
-- Run as rakub_owner (via db/tools/migrate.ps1).

BEGIN;

-- Attendance Log: a manual entry records its source and overtime hours (design).
ALTER TABLE hr.attendance_corrections
  ADD COLUMN source TEXT NULL CHECK (source IN ('computer_login', 'smart_card', 'biometric', 'mobile_gps')),
  ADD COLUMN overtime_minutes INTEGER NULL CHECK (overtime_minutes >= 0);

-- Leave Account (design + spec 13): set an employee's balance of a leave type. The first
-- entry is an opening balance, later ones an adjustment of the difference. Returns the
-- account row key (employee id '-' leave type id).
CREATE FUNCTION hr.set_design_leave_balance(p_employee_id uuid, p_leave_type_id uuid, p_balance_x100 integer,
                                            p_remarks text)
RETURNS text
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_now  integer;
  v_any  boolean;
  v_diff integer;
BEGIN
  IF p_balance_x100 IS NULL OR p_balance_x100 < 0 THEN
    RAISE EXCEPTION 'Balance (days) must be zero or more' USING ERRCODE = 'check_violation';
  END IF;
  SELECT EXISTS (SELECT 1 FROM hr.leave_ledger l WHERE l.employee_id = p_employee_id
                                                  AND l.leave_type_id = p_leave_type_id) INTO v_any;
  v_now := coalesce(hr.leave_balance_x100(p_employee_id, p_leave_type_id, current_date), 0);
  v_diff := p_balance_x100 - v_now;
  IF v_diff <> 0 THEN
    INSERT INTO hr.leave_ledger (employee_id, leave_type_id, entry_date, entry_kind, entry_side, days_x100, remarks)
    VALUES (p_employee_id, p_leave_type_id, current_date,
            CASE WHEN v_any THEN 'adjustment' ELSE 'opening' END,
            CASE WHEN v_diff > 0 THEN 'credit' ELSE 'debit' END, abs(v_diff),
            coalesce(nullif(btrim(p_remarks), ''), 'Leave account entry'));
  END IF;
  RETURN p_employee_id::text || '-' || p_leave_type_id::text;
END
$$;

-- Yearly Training Calendar: each design row is a course of the current fiscal year's
-- calendar with its level of trainee and duration in days.
ALTER TABLE hr.training_calendar_items
  ADD COLUMN trainee_level TEXT NULL,
  ADD COLUMN duration_days SMALLINT NULL CHECK (duration_days > 0);

CREATE FUNCTION hr.add_design_calendar_item(p_course_id uuid, p_trainee_level text, p_duration_days smallint,
                                            p_batches smallint, p_per_batch smallint, p_comments text)
RETURNS uuid
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_fy  smallint := (extract(year FROM current_date) - CASE WHEN extract(month FROM current_date) < 7 THEN 1 ELSE 0 END)::smallint;
  v_cal uuid;
  v_id  uuid;
BEGIN
  SELECT c.id INTO v_cal FROM hr.training_calendars c WHERE c.fiscal_year = v_fy;
  IF v_cal IS NULL THEN
    INSERT INTO hr.training_calendars (fiscal_year) VALUES (v_fy) RETURNING id INTO v_cal;
  END IF;
  INSERT INTO hr.training_calendar_items (calendar_id, course_id, planned_batches, trainees_per_batch, trainee_level,
                                          duration_days, comments)
  VALUES (v_cal, p_course_id, coalesce(p_batches, 1), coalesce(p_per_batch, 1), p_trainee_level, p_duration_days,
          p_comments)
  RETURNING id INTO v_id;
  RETURN v_id;
END
$$;

-- Employee Training History (design): duration as text, start date, in-house / external,
-- feedback score; the end date and institute are optional.
ALTER TABLE hr.employee_external_trainings
  ALTER COLUMN institute_text DROP NOT NULL,
  ALTER COLUMN from_date DROP NOT NULL,
  ALTER COLUMN to_date DROP NOT NULL,
  ADD COLUMN duration_text TEXT NULL,
  ADD COLUMN training_type TEXT NOT NULL DEFAULT 'external' CHECK (training_type IN ('in_house', 'external')),
  ADD COLUMN feedback_score SMALLINT NULL CHECK (feedback_score BETWEEN 0 AND 100);

-- Medical Claim Register (design): date of claim and comments.
ALTER TABLE hr.medical_claims
  ADD COLUMN claim_date DATE NULL,
  ADD COLUMN comments TEXT NULL;

GRANT EXECUTE ON FUNCTION hr.set_design_leave_balance(uuid, uuid, integer, text) TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.add_design_calendar_item(uuid, text, smallint, smallint, smallint, text) TO rakub_app;

SELECT hr.assert_rls_conventions();

COMMIT;
