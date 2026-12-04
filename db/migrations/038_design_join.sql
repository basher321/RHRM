-- 038_design_join.sql  (design conformance: Joining & Release screens of HRMS_TECHNICAL.html)
-- Run as rakub_owner (via db/tools/migrate.ps1).
--
-- The design's Appointment form asks only for the appointment no. and date, name, father's
-- name, address, date of joining, place of posting and comments; designation, post and
-- class are entered on the Employee Register form when the appointment is joined. So these
-- appointment columns may be empty until joining, and joining needs them. Father's name and
-- address are optional on the design form.
-- The design's Transfer Posting form records the Release Order No.

BEGIN;

ALTER TABLE hr.appointments
  ALTER COLUMN designation_id DROP NOT NULL,
  ALTER COLUMN post_id        DROP NOT NULL,
  ALTER COLUMN class_id       DROP NOT NULL,
  ALTER COLUMN father_name_en DROP NOT NULL,
  ALTER COLUMN address_text   DROP NOT NULL,
  ADD CONSTRAINT appointments_joined_service_ck
    CHECK (status <> 'joined' OR (designation_id IS NOT NULL AND post_id IS NOT NULL AND class_id IS NOT NULL));

CREATE OR REPLACE FUNCTION hr.check_appointment_rules() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
BEGIN
  IF NEW.post_id IS NOT NULL THEN
    PERFORM hr.assert_post_allowed(NEW.post_id, NEW.office_id);
  END IF;
  RETURN NEW;
END
$$;

ALTER TABLE hr.transfer_orders ADD COLUMN release_order_no TEXT NULL;

SELECT hr.assert_rls_conventions();

COMMIT;
