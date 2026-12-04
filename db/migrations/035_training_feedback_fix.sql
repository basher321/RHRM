-- 035_training_feedback_fix.sql  (specs/904_gap_04.md)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Fix: hr.check_training_feedback() looked up the nomination and its batch with the caller's
-- row-level security. A self-service trainee cannot see the batch row, so the lookup returned
-- nothing and the trainee's own feedback was refused ("only by the trainee") - SQL tests t131
-- and t133. The lookup now runs through a small SECURITY DEFINER function; every rule of the
-- trigger is unchanged.

BEGIN;

-- The trainee, status and batch coordinator of one nomination (used only by the trigger).
CREATE FUNCTION hr.training_feedback_target(p_nomination_id uuid,
                                            OUT employee_id uuid, OUT status text, OUT coordinator_id uuid)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
  SELECT n.employee_id, n.status, b.coordinator_employee_id
    FROM hr.training_nominations n JOIN hr.training_batches b ON b.id = n.batch_id
   WHERE n.id = p_nomination_id
$$;
REVOKE ALL ON FUNCTION hr.training_feedback_target(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION hr.training_feedback_target(uuid) TO rakub_app;

-- Same rules as in 016_training.sql; only the lookup changed.
CREATE OR REPLACE FUNCTION hr.check_training_feedback() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_emp    uuid;
  v_status text;
  v_coord  uuid;
  v_mine   uuid    := hr.current_employee_id();
BEGIN
  SELECT t.employee_id, t.status, t.coordinator_id INTO v_emp, v_status, v_coord
    FROM hr.training_feedback_target(NEW.nomination_id) t;

  IF NEW.feedback_kind = 'trainee' THEN
    IF NOT v_system AND (v_emp IS NULL OR v_mine IS DISTINCT FROM v_emp) THEN
      RAISE EXCEPTION 'Trainee feedback can be given only by the trainee'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF NOT v_system
        AND NOT ((v_coord IS NOT NULL AND v_mine IS NOT DISTINCT FROM v_coord)
                 OR hr.has_permission('training', 'edit')) THEN
    RAISE EXCEPTION 'Instructor feedback needs the batch coordinator or edit on training'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_status IS NULL THEN
    RAISE EXCEPTION 'Nomination % does not exist or is not visible', NEW.nomination_id
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_status NOT IN ('attended', 'completed') THEN
    RAISE EXCEPTION 'Feedback is only for attended or completed nominations (this one is %)', v_status
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT v_system AND NEW.submitted_by IS DISTINCT FROM hr.current_user_id() THEN
    RAISE EXCEPTION 'submitted_by must be the current user'
      USING ERRCODE = 'check_violation';
  END IF;
  RETURN NEW;
END
$$;

SELECT hr.assert_rls_conventions();

COMMIT;
