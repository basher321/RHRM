-- 014_attendance.sql  (spec 13 - Attendance (M10); numbered 014 because 013 is
-- 013_pay_fixation)
-- Run as rakub_owner (via db/tools/migrate.ps1).
-- Attendance (M10): shifts, office and employee shift assignments, holidays and weekly
-- offs; devices and enrol IDs; punch import (biometric, smart card, computer login,
-- mobile GPS with an office-radius check); approved exemptions; one processed row per
-- employee and day with late, early exit and overtime minutes; corrections with
-- maker-checker; daily and monthly views.
-- Parameters, shifts and holidays: db/seed/013_attendance.sql.
--
-- Time: every clock time is Asia/Dhaka. A punch belongs to date D when
--   (D::timestamp AT TIME ZONE 'Asia/Dhaka') <= punched_at < ((D + 1)::timestamp AT TIME ZONE 'Asia/Dhaka');
-- a shift edge on D is (D + shift time) AT TIME ZONE 'Asia/Dhaka'. The server's own
-- TimeZone setting is never used. Minutes are whole minutes (seconds dropped).
--
-- History periods (office shift assignments, employee shift overrides) are '[)'.
-- employee_device_ids.valid_to is the last valid day (inclusive), like user_roles.
--
-- hr.attendance_punches has no audit trigger (spec: too high volume); each import is
-- recorded in hr.attendance_imports, which is audited. rakub_app cannot write punches,
-- imports or attendance days directly: only hr.import_punches, hr.process_attendance
-- and the correction approval (all SECURITY DEFINER) write them.
--
-- RLS recursion: policies call hr.can_see_employee / hr.current_employee_id (read
-- employees, app_users), hr.can_see_office / hr.has_all_offices / hr.has_permission
-- (SECURITY DEFINER). Nothing reads back into the attendance tables.

BEGIN;

-- =====================================================================================
-- A. Shifts and calendar
-- =====================================================================================

ALTER TABLE hr.offices
  ADD COLUMN latitude_e6  INTEGER NULL CHECK (latitude_e6 BETWEEN -90000000 AND 90000000),
  ADD COLUMN longitude_e6 INTEGER NULL CHECK (longitude_e6 BETWEEN -180000000 AND 180000000);

-- Master (step 03 conventions: is_active, sort_order).
CREATE TABLE hr.shifts (
  id                  uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  shift_code          TEXT        NOT NULL UNIQUE,
  name_en             TEXT        NOT NULL,
  start_time          TIME        NOT NULL,
  end_time            TIME        NOT NULL,
  late_grace_minutes  SMALLINT    NOT NULL DEFAULT 15,
  early_grace_minutes SMALLINT    NOT NULL DEFAULT 0,
  is_provisional      BOOLEAN     NOT NULL DEFAULT false,
  is_active           BOOLEAN     NOT NULL DEFAULT true,
  sort_order          SMALLINT    NOT NULL DEFAULT 100,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT shifts_end_after_start_ck CHECK (end_time > start_time)
);
SELECT hr.attach_standard_triggers('hr.shifts');

CREATE TABLE hr.office_shift_assignments (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  office_id      uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  shift_id       uuid        NOT NULL REFERENCES hr.shifts (id) ON DELETE RESTRICT,
  effective_from DATE        NOT NULL,
  effective_to   DATE        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  -- Its gist index also serves the office_id foreign key.
  CONSTRAINT office_shift_assignments_no_overlap EXCLUDE USING gist
    (office_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX office_shift_assignments_shift_id_idx ON hr.office_shift_assignments (shift_id);
SELECT hr.attach_standard_triggers('hr.office_shift_assignments');

CREATE TABLE hr.employee_shift_overrides (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  shift_id       uuid        NOT NULL REFERENCES hr.shifts (id) ON DELETE RESTRICT,
  effective_from DATE        NOT NULL,
  effective_to   DATE        NULL,
  reason         TEXT        NOT NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  -- Its gist index also serves the employee_id foreign key.
  CONSTRAINT employee_shift_overrides_no_overlap EXCLUDE USING gist
    (employee_id WITH =, daterange(effective_from, effective_to, '[)') WITH &&)
);
CREATE INDEX employee_shift_overrides_shift_id_idx ON hr.employee_shift_overrides (shift_id);
SELECT hr.attach_standard_triggers('hr.employee_shift_overrides');

CREATE TABLE hr.holidays (
  id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  holiday_date DATE        NOT NULL,
  name_en      TEXT        NOT NULL,
  name_bn      TEXT        NULL,
  holiday_kind TEXT        NOT NULL CHECK (holiday_kind IN ('public', 'bank', 'optional', 'special')),
  office_id    uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,   -- NULL = every office
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT holidays_date_office_uq UNIQUE NULLS NOT DISTINCT (holiday_date, office_id)
);
CREATE INDEX holidays_office_id_idx ON hr.holidays (office_id);
SELECT hr.attach_standard_triggers('hr.holidays');

-- Weekly off from parameter weekly_off_days (e.g. 'fri,sat'). The weekday name comes
-- from extract(isodow), not to_char(..., 'dy'), so the server locale never matters.
CREATE FUNCTION hr.is_weekly_off(p_date date) RETURNS boolean
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT (ARRAY['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'])[extract(isodow FROM p_date)::int]
         = ANY (string_to_array(replace(lower(hr.param('weekly_off_days', p_date)), ' ', ''), ','))
$$;

-- A holiday row for that date for every office (office_id NULL), the office itself or
-- any office above it.
CREATE FUNCTION hr.is_holiday(p_office_id uuid, p_date date) RETURNS boolean
LANGUAGE sql STABLE
SET search_path = hr, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM hr.holidays h
     WHERE h.holiday_date = p_date
       AND (h.office_id IS NULL
            OR h.office_id IN (SELECT a.id FROM hr.office_ancestors(p_office_id) AS a (id))))
$$;

-- Employee override valid on p_date, else the assignment of the office of the posting
-- valid on p_date, else shift 'general'.
CREATE FUNCTION hr.shift_for(p_employee_id uuid, p_date date) RETURNS hr.shifts
LANGUAGE plpgsql STABLE
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_shift hr.shifts%ROWTYPE;
BEGIN
  SELECT s.* INTO v_shift
    FROM hr.employee_shift_overrides o JOIN hr.shifts s ON s.id = o.shift_id
   WHERE o.employee_id = p_employee_id
     AND o.effective_from <= p_date AND (o.effective_to IS NULL OR p_date < o.effective_to);
  IF FOUND THEN
    RETURN v_shift;
  END IF;

  SELECT s.* INTO v_shift
    FROM hr.employee_postings p
    JOIN hr.office_shift_assignments a
      ON a.office_id = p.office_id
     AND a.effective_from <= p_date AND (a.effective_to IS NULL OR p_date < a.effective_to)
    JOIN hr.shifts s ON s.id = a.shift_id
   WHERE p.employee_id = p_employee_id
     AND p.effective_from <= p_date AND (p.effective_to IS NULL OR p_date < p.effective_to);
  IF FOUND THEN
    RETURN v_shift;
  END IF;

  SELECT s.* INTO v_shift FROM hr.shifts s WHERE s.shift_code = 'general';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Shift ''general'' does not exist (run the attendance seed)'
      USING ERRCODE = 'no_data_found';
  END IF;
  RETURN v_shift;
END
$$;

-- =====================================================================================
-- B. Devices and enrol IDs
-- =====================================================================================

CREATE TABLE hr.attendance_devices (
  id           uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  device_code  TEXT        NOT NULL UNIQUE,
  device_kind  TEXT        NOT NULL
                 CHECK (device_kind IN ('biometric', 'smart_card', 'computer_login', 'mobile_gps')),
  office_id    uuid        NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  serial_no    TEXT        NULL,
  ip_address   TEXT        NULL,
  last_sync_at timestamptz NULL,
  is_active    BOOLEAN     NOT NULL DEFAULT true,
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT attendance_devices_gps_office_ck CHECK (device_kind <> 'mobile_gps' OR office_id IS NULL)
);
CREATE INDEX attendance_devices_office_id_idx ON hr.attendance_devices (office_id);
SELECT hr.attach_standard_triggers('hr.attendance_devices');

CREATE TABLE hr.employee_device_ids (
  id          uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  device_kind TEXT        NOT NULL
                CHECK (device_kind IN ('biometric', 'smart_card', 'computer_login', 'mobile_gps')),
  enrol_id    TEXT        NOT NULL,
  valid_from  DATE        NOT NULL DEFAULT current_date,
  valid_to    DATE        NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  -- An enrol ID is never reused.
  CONSTRAINT employee_device_ids_kind_enrol_uq UNIQUE (device_kind, enrol_id)
);
CREATE INDEX employee_device_ids_employee_id_idx ON hr.employee_device_ids (employee_id);
SELECT hr.attach_standard_triggers('hr.employee_device_ids');

-- =====================================================================================
-- C. Punch import
-- =====================================================================================

-- One row per import; written once (counts known before the insert), so no updated_at.
CREATE TABLE hr.attendance_imports (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  source         TEXT        NOT NULL,
  file_name      TEXT        NULL,
  rows_total     INTEGER     NOT NULL,
  rows_inserted  INTEGER     NOT NULL,
  rows_duplicate INTEGER     NOT NULL,
  rows_unmatched INTEGER     NOT NULL,
  rows_invalid   INTEGER     NOT NULL,
  imported_by    uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  imported_at    timestamptz NOT NULL DEFAULT now(),
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX attendance_imports_imported_by_idx ON hr.attendance_imports (imported_by);
SELECT hr.attach_standard_triggers('hr.attendance_imports');

-- High volume: BIGINT identity key, no audit trigger, never updated.
CREATE TABLE hr.attendance_punches (
  id             BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  import_id      uuid        NOT NULL REFERENCES hr.attendance_imports (id) ON DELETE RESTRICT,
  device_id      uuid        NULL REFERENCES hr.attendance_devices (id) ON DELETE RESTRICT,
  device_kind    TEXT        NOT NULL
                   CHECK (device_kind IN ('biometric', 'smart_card', 'computer_login', 'mobile_gps')),
  enrol_id       TEXT        NOT NULL,
  employee_id    uuid        NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  punched_at     timestamptz NOT NULL,
  latitude_e6    INTEGER     NULL,
  longitude_e6   INTEGER     NULL,
  accuracy_m     INTEGER     NULL,
  is_valid       BOOLEAN     NOT NULL DEFAULT true,
  invalid_reason TEXT        NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT attendance_punches_kind_enrol_at_uq UNIQUE (device_kind, enrol_id, punched_at)
);
-- Spec indexes; the first also serves the employee_id foreign key.
CREATE INDEX attendance_punches_employee_at_idx ON hr.attendance_punches (employee_id, punched_at);
CREATE INDEX attendance_punches_at_brin         ON hr.attendance_punches USING brin (punched_at);
CREATE INDEX attendance_punches_import_id_idx   ON hr.attendance_punches (import_id);
CREATE INDEX attendance_punches_device_id_idx   ON hr.attendance_punches (device_id);

-- Great-circle distance in metres (haversine, R = 6,371,000 m) between two points in
-- micro-degrees. Float is used only inside; the result is a whole number of metres.
CREATE FUNCTION hr.distance_m(p_lat1_e6 integer, p_lon1_e6 integer,
                              p_lat2_e6 integer, p_lon2_e6 integer) RETURNS integer
LANGUAGE sql IMMUTABLE
SET search_path = hr, pg_temp
AS $$
  SELECT CASE
           WHEN p_lat1_e6 IS NULL OR p_lon1_e6 IS NULL OR p_lat2_e6 IS NULL OR p_lon2_e6 IS NULL THEN NULL
           ELSE round(2 * 6371000.0 * asin(least(1.0, sqrt(
                  power(sin(radians((p_lat2_e6 - p_lat1_e6)::double precision / 1000000.0) / 2), 2)
                  + cos(radians(p_lat1_e6::double precision / 1000000.0))
                    * cos(radians(p_lat2_e6::double precision / 1000000.0))
                    * power(sin(radians((p_lon2_e6 - p_lon1_e6)::double precision / 1000000.0) / 2), 2)))))::integer
         END
$$;

-- p_rows: JSON array of {device_code?, device_kind, enrol_id, punched_at, lat_e6?,
-- lon_e6?, accuracy_m?}. punched_at with an offset or 'Z' is taken as written; without
-- one it is Asia/Dhaka local time.
--   invalid    - not stored: device_kind missing or not in the list, enrol_id empty, or
--                punched_at / coordinates that cannot be read;
--   duplicate  - same (device_kind, enrol_id, punched_at) earlier in the payload or
--                already stored;
--   unmatched  - stored with employee_id NULL (no enrol ID valid on the punch date);
--   inserted   - every stored row, including unmatched and GPS-invalid rows.
-- An unknown device_code stores device_id NULL. A mobile_gps punch of a matched
-- employee is stored with is_valid = false and reason 'no office location' when the
-- office of the posting valid on the punch date has no coordinates, or 'outside office
-- radius' when its distance exceeds gps_radius_m or the punch has no coordinates.
CREATE FUNCTION hr.import_punches(p_source text, p_file_name text, p_rows jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_import  uuid := gen_random_uuid();
  v_total   integer;
  v_invalid integer := 0;
  v_ord     bigint[]      := '{}';
  v_kind    text[]        := '{}';
  v_enrol   text[]        := '{}';
  v_at      timestamptz[] := '{}';
  v_code    text[]        := '{}';
  v_lat     integer[]     := '{}';
  v_lon     integer[]     := '{}';
  v_acc     integer[]     := '{}';
  v_k       text;
  v_e       text;
  v_t       text;
  v_ts      timestamptz;
  v_la      integer;
  v_lo      integer;
  v_ac      integer;
  r         record;
BEGIN
  IF NOT hr.has_permission('attendance', 'create') THEN
    RAISE EXCEPTION 'Importing punches needs create on attendance'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_rows IS NULL OR jsonb_typeof(p_rows) <> 'array' THEN
    RAISE EXCEPTION 'import_punches: p_rows must be a JSON array'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF p_source IS NULL OR btrim(p_source) = '' THEN
    RAISE EXCEPTION 'import_punches: p_source is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  v_total := jsonb_array_length(p_rows);

  -- Read and check each row.
  FOR r IN SELECT x.value AS j, x.ord FROM jsonb_array_elements(p_rows) WITH ORDINALITY AS x (value, ord) LOOP
    v_k := r.j ->> 'device_kind';
    v_e := btrim(r.j ->> 'enrol_id');
    v_t := btrim(r.j ->> 'punched_at');
    IF v_k IS NULL OR v_k NOT IN ('biometric', 'smart_card', 'computer_login', 'mobile_gps')
       OR v_e IS NULL OR v_e = '' OR v_t IS NULL OR v_t = '' THEN
      v_invalid := v_invalid + 1;
      CONTINUE;
    END IF;
    BEGIN
      IF v_t ~ '([Zz]|[+-][0-9]{2}(:?[0-9]{2})?)$' THEN
        v_ts := v_t::timestamptz;
      ELSE
        v_ts := (v_t::timestamp) AT TIME ZONE 'Asia/Dhaka';
      END IF;
      v_la := (r.j ->> 'lat_e6')::integer;
      v_lo := (r.j ->> 'lon_e6')::integer;
      v_ac := (r.j ->> 'accuracy_m')::integer;
    EXCEPTION WHEN OTHERS THEN
      v_invalid := v_invalid + 1;
      CONTINUE;
    END;
    v_ord   := v_ord   || r.ord;
    v_kind  := v_kind  || v_k;
    v_enrol := v_enrol || v_e;
    v_at    := v_at    || v_ts;
    v_code  := v_code  || (r.j ->> 'device_code');
    v_lat   := v_lat   || v_la;
    v_lon   := v_lon   || v_lo;
    v_acc   := v_acc   || v_ac;
  END LOOP;

  -- Resolve, store and record the import in one statement (the import row and its
  -- punches are inserted together; foreign keys are checked at the end of it).
  WITH src AS (
    SELECT * FROM unnest(v_ord, v_kind, v_enrol, v_at, v_code, v_lat, v_lon, v_acc)
             AS t (ord, device_kind, enrol_id, punched_at, device_code, lat_e6, lon_e6, accuracy_m)
  ),
  dedup AS (
    SELECT DISTINCT ON (s.device_kind, s.enrol_id, s.punched_at) s.*,
           (s.punched_at AT TIME ZONE 'Asia/Dhaka')::date AS local_date
      FROM src s
     ORDER BY s.device_kind, s.enrol_id, s.punched_at, s.ord
  ),
  resolved AS (
    SELECT d.*, dv.id AS device_id, ed.employee_id, o.latitude_e6 AS office_lat, o.longitude_e6 AS office_lon
      FROM dedup d
      LEFT JOIN hr.attendance_devices dv ON dv.device_code = d.device_code
      LEFT JOIN hr.employee_device_ids ed
             ON ed.device_kind = d.device_kind AND ed.enrol_id = d.enrol_id
            AND ed.valid_from <= d.local_date AND (ed.valid_to IS NULL OR d.local_date <= ed.valid_to)
      LEFT JOIN hr.employee_postings p
             ON d.device_kind = 'mobile_gps' AND p.employee_id = ed.employee_id
            AND p.effective_from <= d.local_date AND (p.effective_to IS NULL OR d.local_date < p.effective_to)
      LEFT JOIN hr.offices o ON o.id = p.office_id
  ),
  checked AS (
    SELECT r2.*,
           CASE
             WHEN r2.device_kind <> 'mobile_gps' OR r2.employee_id IS NULL THEN NULL
             WHEN r2.office_lat IS NULL OR r2.office_lon IS NULL THEN 'no office location'
             WHEN r2.lat_e6 IS NULL OR r2.lon_e6 IS NULL
                  OR hr.distance_m(r2.lat_e6, r2.lon_e6, r2.office_lat, r2.office_lon)
                     > hr.param('gps_radius_m', r2.local_date)::integer
               THEN 'outside office radius'
           END AS invalid_reason
      FROM resolved r2
  ),
  ins AS (
    INSERT INTO hr.attendance_punches (import_id, device_id, device_kind, enrol_id, employee_id, punched_at,
                                       latitude_e6, longitude_e6, accuracy_m, is_valid, invalid_reason)
    SELECT v_import, c.device_id, c.device_kind, c.enrol_id, c.employee_id, c.punched_at,
           c.lat_e6, c.lon_e6, c.accuracy_m, c.invalid_reason IS NULL, c.invalid_reason
      FROM checked c
     ORDER BY c.ord
    ON CONFLICT (device_kind, enrol_id, punched_at) DO NOTHING
    RETURNING employee_id
  )
  INSERT INTO hr.attendance_imports (id, source, file_name, rows_total, rows_inserted, rows_duplicate,
                                     rows_unmatched, rows_invalid, imported_by)
  SELECT v_import, p_source, p_file_name, v_total,
         (SELECT count(*) FROM ins),
         v_total - v_invalid - (SELECT count(*) FROM ins),
         (SELECT count(*) FROM ins WHERE ins.employee_id IS NULL),
         v_invalid,
         hr.current_user_id();

  UPDATE hr.attendance_devices dv
     SET last_sync_at = now()
   WHERE dv.device_code IN (SELECT DISTINCT c FROM unnest(v_code) AS u (c) WHERE c IS NOT NULL);

  RETURN v_import;
END
$$;

-- =====================================================================================
-- D. Exemptions
-- =====================================================================================

CREATE TABLE hr.attendance_exemptions (
  id             uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id    uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  exemption_kind TEXT        NOT NULL CHECK (exemption_kind IN ('tour', 'training', 'official_duty', 'other')),
  from_date      DATE        NOT NULL,
  to_date        DATE        NOT NULL,
  order_no       TEXT        NULL,
  reason         TEXT        NOT NULL,
  created_by     uuid        NOT NULL DEFAULT hr.current_user_id()
                   REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_by    uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  approved_at    timestamptz NULL,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT attendance_exemptions_dates_ck CHECK (to_date >= from_date)
);
CREATE INDEX attendance_exemptions_employee_from_idx ON hr.attendance_exemptions (employee_id, from_date);
CREATE INDEX attendance_exemptions_created_by_idx    ON hr.attendance_exemptions (created_by);
CREATE INDEX attendance_exemptions_approved_by_idx   ON hr.attendance_exemptions (approved_by);
SELECT hr.attach_standard_triggers('hr.attendance_exemptions');

-- Insert: not yet approved, created_by = current user, create on attendance and the
-- employee visible. Approve (setting approved_by): approve on attendance, the employee
-- visible, not the creator; approved_by/approved_at are set here. An approval is never
-- changed or removed. Other changes: create or edit on attendance and the employee visible.
CREATE FUNCTION hr.check_attendance_exemption() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system boolean := current_user = 'rakub_owner';
  v_me     uuid    := hr.current_user_id();
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.approved_by IS NOT NULL OR NEW.approved_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new exemption cannot be approved yet'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.created_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'created_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (hr.has_permission('attendance', 'create') AND hr.can_see_employee(NEW.employee_id)) THEN
        RAISE EXCEPTION 'Creating an exemption needs create on attendance and the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.employee_id IS DISTINCT FROM OLD.employee_id OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'employee_id and created_by of an exemption cannot change'
      USING ERRCODE = 'check_violation';
  END IF;

  IF OLD.approved_by IS NULL AND NEW.approved_by IS NOT NULL THEN
    IF NOT v_system THEN
      IF NOT hr.has_permission('attendance', 'approve') THEN
        RAISE EXCEPTION 'Approving an exemption needs approve on attendance'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF NOT hr.can_see_employee(NEW.employee_id) THEN
        RAISE EXCEPTION 'Approving an exemption needs the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
      IF v_me IS NOT DISTINCT FROM OLD.created_by THEN
        RAISE EXCEPTION 'The creator cannot approve their own exemption'
          USING ERRCODE = 'check_violation';
      END IF;
    END IF;
    NEW.approved_by := v_me;
    NEW.approved_at := now();
    RETURN NEW;
  END IF;

  IF NEW.approved_by IS DISTINCT FROM OLD.approved_by OR NEW.approved_at IS DISTINCT FROM OLD.approved_at THEN
    RAISE EXCEPTION 'An approval is set only by approving and never changes'
      USING ERRCODE = 'check_violation';
  END IF;
  IF NOT v_system
     AND NOT ((hr.has_permission('attendance', 'create') OR hr.has_permission('attendance', 'edit'))
              AND hr.can_see_employee(NEW.employee_id)) THEN
    RAISE EXCEPTION 'Changing an exemption needs create or edit on attendance and the employee visible'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_attendance_exemption BEFORE INSERT OR UPDATE ON hr.attendance_exemptions
  FOR EACH ROW EXECUTE FUNCTION hr.check_attendance_exemption();

-- =====================================================================================
-- E. Daily attendance
-- =====================================================================================

CREATE TABLE hr.attendance_days (
  id                 uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id        uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  att_date           DATE        NOT NULL,
  office_id          uuid        NOT NULL REFERENCES hr.offices (id) ON DELETE RESTRICT,
  shift_id           uuid        NOT NULL REFERENCES hr.shifts (id) ON DELETE RESTRICT,
  first_in           timestamptz NULL,
  last_out           timestamptz NULL,
  worked_minutes     INTEGER     NOT NULL DEFAULT 0,
  late_minutes       INTEGER     NOT NULL DEFAULT 0,
  early_exit_minutes INTEGER     NOT NULL DEFAULT 0,
  overtime_minutes   INTEGER     NOT NULL DEFAULT 0,
  missing_out        BOOLEAN     NOT NULL DEFAULT false,
  holiday_work       BOOLEAN     NOT NULL DEFAULT false,
  day_status         TEXT        NOT NULL
                       CHECK (day_status IN ('present', 'late', 'half_day', 'absent', 'leave', 'tour',
                                             'training', 'official_duty', 'holiday', 'weekly_off')),
  sources            TEXT[]      NOT NULL DEFAULT '{}',
  is_manual          BOOLEAN     NOT NULL DEFAULT false,
  processed_at       timestamptz NOT NULL DEFAULT now(),
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now(),
  -- Also serves the employee_id foreign key.
  CONSTRAINT attendance_days_employee_date_uq UNIQUE (employee_id, att_date)
);
CREATE INDEX attendance_days_office_date_idx ON hr.attendance_days (office_id, att_date);
CREATE INDEX attendance_days_date_status_idx ON hr.attendance_days (att_date, day_status);
CREATE INDEX attendance_days_shift_id_idx    ON hr.attendance_days (shift_id);
SELECT hr.attach_standard_triggers('hr.attendance_days');

-- One row per employee with a posting valid on p_date (in the p_office_id tree when
-- given) and status kind 'active' or 'suspended'. Rules, in order:
--   1. approved exemption covering the date -> tour / training / official_duty
--      ('other' -> official_duty; if several: tour, training, official_duty);
--   2. holiday or weekly off, no valid punch -> holiday (checked first) / weekly_off;
--   3. holiday or weekly off with valid punches -> present, holiday_work,
--      overtime = worked;
--   4. no valid punch -> absent;
--   5. first_in / last_out / worked / late / early exit / overtime and the
--      half_day / late / present status.
-- A valid punch: is_valid, matched to the employee, inside the Asia/Dhaka day.
-- Upsert: rows with is_manual = true are never touched; an existing row is written only
-- when a value differs, so re-processing writes nothing. Returns rows written.
CREATE FUNCTION hr.process_attendance(p_date date, p_office_id uuid DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_day_start timestamptz;
  v_day_end   timestamptz;
  v_off       boolean;
  v_ot        integer;
  v_half      integer;
  v_general   uuid;
  v_rows      integer;
BEGIN
  IF p_date IS NULL THEN
    RAISE EXCEPTION 'process_attendance: the date is required'
      USING ERRCODE = 'invalid_parameter_value';
  END IF;
  IF NOT hr.has_permission('attendance', 'edit') THEN
    RAISE EXCEPTION 'Processing attendance needs edit on attendance'
      USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_office_id IS NULL THEN
    IF NOT hr.has_all_offices() THEN
      RAISE EXCEPTION 'Processing attendance for every office needs all-offices scope'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
  ELSIF NOT hr.can_see_office(p_office_id) THEN
    RAISE EXCEPTION 'Processing attendance needs the office in your scope'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  v_day_start := (p_date::timestamp) AT TIME ZONE 'Asia/Dhaka';
  v_day_end   := ((p_date + 1)::timestamp) AT TIME ZONE 'Asia/Dhaka';
  v_off       := hr.is_weekly_off(p_date);
  v_ot        := hr.param('overtime_after_minutes', p_date)::integer;
  v_half      := hr.param('attendance_min_minutes_half_day', p_date)::integer;
  SELECT id INTO v_general FROM hr.shifts WHERE shift_code = 'general';
  IF v_general IS NULL THEN
    RAISE EXCEPTION 'Shift ''general'' does not exist (run the attendance seed)'
      USING ERRCODE = 'no_data_found';
  END IF;

  WITH pop AS (
    SELECT p.employee_id, p.office_id
      FROM hr.employee_postings p
      JOIN hr.employee_status_history sh
        ON sh.employee_id = p.employee_id
       AND sh.effective_from <= p_date AND (sh.effective_to IS NULL OR p_date < sh.effective_to)
      JOIN hr.employment_statuses st ON st.id = sh.status_id AND st.status_kind IN ('active', 'suspended')
     WHERE p.effective_from <= p_date AND (p.effective_to IS NULL OR p_date < p.effective_to)
       AND (p_office_id IS NULL
            OR p.office_id IN (SELECT d.id FROM hr.office_descendants(p_office_id) AS d (id)))
  ),
  hol AS (
    SELECT o.office_id, hr.is_holiday(o.office_id, p_date) AS is_hol
      FROM (SELECT DISTINCT office_id FROM pop) o
  ),
  base AS (
    SELECT b.employee_id, b.office_id, s.id AS shift_id,
           (p_date + s.start_time) AT TIME ZONE 'Asia/Dhaka' AS s_start,
           (p_date + s.end_time)   AT TIME ZONE 'Asia/Dhaka' AS s_end,
           s.late_grace_minutes AS late_grace, s.early_grace_minutes AS early_grace,
           (h.is_hol OR v_off) AS off_day, h.is_hol,
           ex.ex_status,
           coalesce(pu.n, 0) AS n, pu.fi,
           CASE WHEN pu.lo > pu.fi THEN pu.lo END AS lo,
           coalesce(pu.src, '{}') AS src
      FROM pop b
      JOIN hol h ON h.office_id = b.office_id
      LEFT JOIN LATERAL (
        SELECT o.shift_id FROM hr.employee_shift_overrides o
         WHERE o.employee_id = b.employee_id
           AND o.effective_from <= p_date AND (o.effective_to IS NULL OR p_date < o.effective_to)) ov ON true
      LEFT JOIN LATERAL (
        SELECT a.shift_id FROM hr.office_shift_assignments a
         WHERE a.office_id = b.office_id
           AND a.effective_from <= p_date AND (a.effective_to IS NULL OR p_date < a.effective_to)) oa ON true
      JOIN hr.shifts s ON s.id = coalesce(ov.shift_id, oa.shift_id, v_general)
      LEFT JOIN LATERAL (
        SELECT CASE x.exemption_kind WHEN 'tour' THEN 'tour' WHEN 'training' THEN 'training'
                                     ELSE 'official_duty' END AS ex_status
          FROM hr.attendance_exemptions x
         WHERE x.employee_id = b.employee_id AND x.approved_at IS NOT NULL
           AND x.from_date <= p_date AND x.to_date >= p_date
         ORDER BY CASE x.exemption_kind WHEN 'tour' THEN 1 WHEN 'training' THEN 2
                                        WHEN 'official_duty' THEN 3 ELSE 4 END
         LIMIT 1) ex ON true
      LEFT JOIN LATERAL (
        SELECT count(*) AS n, min(ap.punched_at) AS fi, max(ap.punched_at) AS lo,
               array_agg(DISTINCT ap.device_kind ORDER BY ap.device_kind) AS src
          FROM hr.attendance_punches ap
         WHERE ap.employee_id = b.employee_id AND ap.is_valid
           AND ap.punched_at >= v_day_start AND ap.punched_at < v_day_end) pu ON true
  ),
  mins AS (
    SELECT b.*,
           CASE WHEN b.n > 0 AND b.lo IS NOT NULL
                THEN floor(extract(epoch FROM (b.lo - b.fi)) / 60)::integer ELSE 0 END AS worked,
           CASE WHEN b.n > 0 AND b.fi > b.s_start + make_interval(mins => b.late_grace)
                THEN floor(extract(epoch FROM (b.fi - b.s_start)) / 60)::integer ELSE 0 END AS late_raw,
           CASE WHEN b.n > 0 AND b.lo IS NOT NULL AND b.lo < b.s_end - make_interval(mins => b.early_grace)
                THEN floor(extract(epoch FROM (b.s_end - b.lo)) / 60)::integer ELSE 0 END AS early_raw,
           CASE WHEN b.n > 0 AND b.lo IS NOT NULL
                     AND floor(extract(epoch FROM (b.lo - b.s_end)) / 60) >= v_ot
                THEN floor(extract(epoch FROM (b.lo - b.s_end)) / 60)::integer ELSE 0 END AS ot_raw
      FROM base b
  ),
  rows_out AS (
    SELECT m.employee_id, m.office_id, m.shift_id,
           CASE WHEN m.ex_status IS NULL AND m.n > 0 THEN m.fi END                       AS first_in,
           CASE WHEN m.ex_status IS NULL AND m.n > 0 THEN m.lo END                       AS last_out,
           CASE WHEN m.ex_status IS NULL THEN m.worked ELSE 0 END                        AS worked_minutes,
           CASE WHEN m.ex_status IS NULL AND NOT m.off_day THEN m.late_raw ELSE 0 END    AS late_minutes,
           CASE WHEN m.ex_status IS NULL AND NOT m.off_day THEN m.early_raw ELSE 0 END   AS early_exit_minutes,
           CASE WHEN m.ex_status IS NOT NULL THEN 0
                WHEN m.off_day THEN m.worked
                ELSE m.ot_raw END                                                        AS overtime_minutes,
           (m.ex_status IS NULL AND m.n > 0 AND m.lo IS NULL)                            AS missing_out,
           (m.ex_status IS NULL AND m.n > 0 AND m.off_day)                               AS holiday_work,
           CASE WHEN m.ex_status IS NOT NULL THEN m.ex_status
                WHEN m.off_day AND m.n = 0 THEN CASE WHEN m.is_hol THEN 'holiday' ELSE 'weekly_off' END
                WHEN m.off_day THEN 'present'
                WHEN m.n = 0 THEN 'absent'
                WHEN m.lo IS NOT NULL AND m.worked < v_half THEN 'half_day'
                WHEN m.late_raw > 0 THEN 'late'
                ELSE 'present' END                                                       AS day_status,
           CASE WHEN m.ex_status IS NULL THEN m.src ELSE '{}'::text[] END                AS sources
      FROM mins m
  )
  INSERT INTO hr.attendance_days AS ad
         (employee_id, att_date, office_id, shift_id, first_in, last_out, worked_minutes, late_minutes,
          early_exit_minutes, overtime_minutes, missing_out, holiday_work, day_status, sources,
          is_manual, processed_at)
  SELECT r.employee_id, p_date, r.office_id, r.shift_id, r.first_in, r.last_out, r.worked_minutes,
         r.late_minutes, r.early_exit_minutes, r.overtime_minutes, r.missing_out, r.holiday_work,
         r.day_status, r.sources, false, now()
    FROM rows_out r
  ON CONFLICT (employee_id, att_date) DO UPDATE
     SET office_id          = EXCLUDED.office_id,
         shift_id           = EXCLUDED.shift_id,
         first_in           = EXCLUDED.first_in,
         last_out           = EXCLUDED.last_out,
         worked_minutes     = EXCLUDED.worked_minutes,
         late_minutes       = EXCLUDED.late_minutes,
         early_exit_minutes = EXCLUDED.early_exit_minutes,
         overtime_minutes   = EXCLUDED.overtime_minutes,
         missing_out        = EXCLUDED.missing_out,
         holiday_work       = EXCLUDED.holiday_work,
         day_status         = EXCLUDED.day_status,
         sources            = EXCLUDED.sources,
         processed_at       = EXCLUDED.processed_at
   WHERE NOT ad.is_manual
     AND (ad.office_id, ad.shift_id, ad.first_in, ad.last_out, ad.worked_minutes, ad.late_minutes,
          ad.early_exit_minutes, ad.overtime_minutes, ad.missing_out, ad.holiday_work, ad.day_status,
          ad.sources)
         IS DISTINCT FROM
         (EXCLUDED.office_id, EXCLUDED.shift_id, EXCLUDED.first_in, EXCLUDED.last_out,
          EXCLUDED.worked_minutes, EXCLUDED.late_minutes, EXCLUDED.early_exit_minutes,
          EXCLUDED.overtime_minutes, EXCLUDED.missing_out, EXCLUDED.holiday_work, EXCLUDED.day_status,
          EXCLUDED.sources);
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END
$$;

-- =====================================================================================
-- F. Corrections
-- =====================================================================================

CREATE TABLE hr.attendance_corrections (
  id               uuid        PRIMARY KEY DEFAULT gen_random_uuid(),
  employee_id      uuid        NOT NULL REFERENCES hr.employees (id) ON DELETE RESTRICT,
  att_date         DATE        NOT NULL,
  requested_in     TIME        NULL,
  requested_out    TIME        NULL,
  requested_status TEXT        NULL
                     CHECK (requested_status IN ('present', 'late', 'half_day', 'absent', 'leave', 'tour',
                                                 'training', 'official_duty', 'holiday', 'weekly_off')),
  reason           TEXT        NOT NULL,
  status           TEXT        NOT NULL DEFAULT 'submitted'
                     CHECK (status IN ('submitted', 'approved', 'rejected', 'withdrawn')),
  submitted_by     uuid        NOT NULL DEFAULT hr.current_user_id()
                     REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  decided_by       uuid        NULL REFERENCES hr.app_users (id) ON DELETE RESTRICT,
  decided_at       timestamptz NULL,
  decision_note    TEXT        NULL,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);
-- Also serves the employee_id foreign key.
CREATE INDEX attendance_corrections_employee_date_idx ON hr.attendance_corrections (employee_id, att_date);
CREATE INDEX attendance_corrections_submitted_by_idx  ON hr.attendance_corrections (submitted_by);
CREATE INDEX attendance_corrections_decided_by_idx    ON hr.attendance_corrections (decided_by);
SELECT hr.attach_standard_triggers('hr.attendance_corrections');

-- Insert: status submitted, submitted_by = current user; the employee themself, or edit
-- on attendance and the employee visible. While submitted the submitter may change the
-- request. submitted -> approved / rejected: approve on attendance, the employee visible,
-- not the submitter. submitted -> withdrawn: the submitter. Final statuses never change.
CREATE FUNCTION hr.check_attendance_correction() RETURNS trigger
LANGUAGE plpgsql
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_system  boolean := current_user = 'rakub_owner';
  v_me      uuid    := hr.current_user_id();
  v_changed text[];
  v_allowed text[];
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status <> 'submitted' THEN
      RAISE EXCEPTION 'A new correction must start as submitted (got %)', NEW.status
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.decided_by IS NOT NULL OR NEW.decided_at IS NOT NULL THEN
      RAISE EXCEPTION 'A new correction cannot carry a decision'
        USING ERRCODE = 'check_violation';
    END IF;
    IF NOT v_system THEN
      IF NEW.submitted_by IS DISTINCT FROM v_me THEN
        RAISE EXCEPTION 'submitted_by must be the current user'
          USING ERRCODE = 'check_violation';
      END IF;
      IF NOT (coalesce(hr.current_employee_id() = NEW.employee_id, false)
              OR (hr.has_permission('attendance', 'edit') AND hr.can_see_employee(NEW.employee_id))) THEN
        RAISE EXCEPTION 'Submitting a correction needs your own record, or edit on attendance and the employee visible'
          USING ERRCODE = 'insufficient_privilege';
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  IF OLD.status <> 'submitted' THEN
    RAISE EXCEPTION 'Correction % is %; it can no longer change', OLD.id, OLD.status
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status = 'submitted' THEN
    v_allowed := ARRAY['requested_in', 'requested_out', 'requested_status', 'reason'];
  ELSIF NEW.status IN ('approved', 'rejected') THEN
    v_allowed := ARRAY['status', 'decision_note'];
  ELSIF NEW.status = 'withdrawn' THEN
    v_allowed := ARRAY['status'];
  ELSE
    RAISE EXCEPTION 'A correction cannot go from % to %', OLD.status, NEW.status
      USING ERRCODE = 'check_violation';
  END IF;

  SELECT array_agg(n.key ORDER BY n.key) INTO v_changed
    FROM jsonb_each(to_jsonb(NEW)) AS n (key, value)
   WHERE (to_jsonb(OLD) -> n.key) IS DISTINCT FROM n.value
     AND n.key <> 'updated_at'
     AND n.key <> ALL (v_allowed);
  IF v_changed IS NOT NULL THEN
    RAISE EXCEPTION 'Correction % (% -> %): % cannot be changed',
      OLD.id, OLD.status, NEW.status, array_to_string(v_changed, ', ')
      USING ERRCODE = 'check_violation';
  END IF;

  IF NEW.status IN ('submitted', 'withdrawn') THEN
    IF NOT v_system AND v_me IS DISTINCT FROM OLD.submitted_by THEN
      RAISE EXCEPTION 'Only the submitter can change or withdraw a correction'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN NEW;
  END IF;

  -- submitted -> approved / rejected.
  IF NOT v_system THEN
    IF NOT hr.has_permission('attendance', 'approve') THEN
      RAISE EXCEPTION 'Deciding a correction needs approve on attendance'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NOT hr.can_see_employee(NEW.employee_id) THEN
      RAISE EXCEPTION 'Deciding a correction needs the employee visible'
        USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF v_me IS NOT DISTINCT FROM OLD.submitted_by THEN
      RAISE EXCEPTION 'The submitter cannot decide their own correction'
        USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  NEW.decided_by := v_me;
  NEW.decided_at := now();
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_20_attendance_correction BEFORE INSERT OR UPDATE ON hr.attendance_corrections
  FOR EACH ROW EXECUTE FUNCTION hr.check_attendance_correction();

-- On approve: the attendance_days row of that employee and date becomes manual.
--   Requested times: first_in = requested_in (else the earliest valid punch), last_out =
--   requested_out (else the latest valid punch when it differs from first_in); the
--   minutes and status follow rules 3 and 5 of hr.process_attendance; requested_status,
--   when also given, replaces the computed status.
--   Only requested_status: that status, times and minutes kept (or empty if no row).
-- Punches are never changed. SECURITY DEFINER; trg_20 has checked the approver.
CREATE FUNCTION hr.apply_attendance_correction() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = hr, pg_temp
AS $$
DECLARE
  v_d         date := NEW.att_date;
  v_office    uuid;
  v_shift     hr.shifts%ROWTYPE;
  v_off       boolean;
  v_is_hol    boolean;
  v_ot        integer;
  v_half      integer;
  v_s_start   timestamptz;
  v_s_end     timestamptz;
  v_fi        timestamptz;
  v_lo        timestamptz;
  v_src       text[];
  v_worked    integer := 0;
  v_late      integer := 0;
  v_early     integer := 0;
  v_overtime  integer := 0;
  v_missing   boolean := false;
  v_hwork     boolean := false;
  v_status    text;
  v_existing  hr.attendance_days%ROWTYPE;
BEGIN
  SELECT p.office_id INTO v_office
    FROM hr.employee_postings p
   WHERE p.employee_id = NEW.employee_id
     AND p.effective_from <= v_d AND (p.effective_to IS NULL OR v_d < p.effective_to);
  IF v_office IS NULL THEN
    RAISE EXCEPTION 'The employee has no posting valid on %; the correction cannot be applied', v_d
      USING ERRCODE = 'check_violation';
  END IF;
  v_shift := hr.shift_for(NEW.employee_id, v_d);
  SELECT * INTO v_existing FROM hr.attendance_days WHERE employee_id = NEW.employee_id AND att_date = v_d;

  IF NEW.requested_in IS NULL AND NEW.requested_out IS NULL THEN
    -- Status only.
    INSERT INTO hr.attendance_days AS ad (employee_id, att_date, office_id, shift_id, day_status, is_manual)
    VALUES (NEW.employee_id, v_d, v_office, v_shift.id, NEW.requested_status, true)
    ON CONFLICT (employee_id, att_date) DO UPDATE
       SET day_status = EXCLUDED.day_status, is_manual = true, processed_at = now();
    RETURN NULL;
  END IF;

  v_off    := hr.is_weekly_off(v_d);
  v_is_hol := hr.is_holiday(v_office, v_d);
  v_off    := v_off OR v_is_hol;
  v_ot     := hr.param('overtime_after_minutes', v_d)::integer;
  v_half   := hr.param('attendance_min_minutes_half_day', v_d)::integer;
  v_s_start := (v_d + v_shift.start_time) AT TIME ZONE 'Asia/Dhaka';
  v_s_end   := (v_d + v_shift.end_time)   AT TIME ZONE 'Asia/Dhaka';

  SELECT min(ap.punched_at), max(ap.punched_at),
         coalesce(array_agg(DISTINCT ap.device_kind ORDER BY ap.device_kind), '{}')
    INTO v_fi, v_lo, v_src
    FROM hr.attendance_punches ap
   WHERE ap.employee_id = NEW.employee_id AND ap.is_valid
     AND ap.punched_at >= (v_d::timestamp) AT TIME ZONE 'Asia/Dhaka'
     AND ap.punched_at <  ((v_d + 1)::timestamp) AT TIME ZONE 'Asia/Dhaka';
  IF v_lo IS NOT DISTINCT FROM v_fi THEN
    v_lo := NULL;
  END IF;
  IF NEW.requested_in IS NOT NULL THEN
    v_fi := (v_d + NEW.requested_in) AT TIME ZONE 'Asia/Dhaka';
  END IF;
  IF NEW.requested_out IS NOT NULL THEN
    v_lo := (v_d + NEW.requested_out) AT TIME ZONE 'Asia/Dhaka';
  END IF;
  IF v_fi IS NULL AND v_lo IS NOT NULL THEN
    v_fi := v_lo;
    v_lo := NULL;
  END IF;
  IF v_lo IS NOT NULL AND v_lo <= v_fi THEN
    RAISE EXCEPTION 'The corrected out time is not after the in time on %', v_d
      USING ERRCODE = 'check_violation';
  END IF;

  v_missing := v_lo IS NULL;
  IF NOT v_missing THEN
    v_worked := floor(extract(epoch FROM (v_lo - v_fi)) / 60)::integer;
  END IF;
  IF v_off THEN
    v_hwork    := true;
    v_overtime := v_worked;
    v_status   := 'present';
  ELSE
    IF v_fi > v_s_start + make_interval(mins => v_shift.late_grace_minutes) THEN
      v_late := floor(extract(epoch FROM (v_fi - v_s_start)) / 60)::integer;
    END IF;
    IF NOT v_missing AND v_lo < v_s_end - make_interval(mins => v_shift.early_grace_minutes) THEN
      v_early := floor(extract(epoch FROM (v_s_end - v_lo)) / 60)::integer;
    END IF;
    IF NOT v_missing AND floor(extract(epoch FROM (v_lo - v_s_end)) / 60) >= v_ot THEN
      v_overtime := floor(extract(epoch FROM (v_lo - v_s_end)) / 60)::integer;
    END IF;
    v_status := CASE WHEN NOT v_missing AND v_worked < v_half THEN 'half_day'
                     WHEN v_late > 0 THEN 'late'
                     ELSE 'present' END;
  END IF;
  v_status := coalesce(NEW.requested_status, v_status);

  INSERT INTO hr.attendance_days AS ad
         (employee_id, att_date, office_id, shift_id, first_in, last_out, worked_minutes, late_minutes,
          early_exit_minutes, overtime_minutes, missing_out, holiday_work, day_status, sources,
          is_manual, processed_at)
  VALUES (NEW.employee_id, v_d, v_office, v_shift.id, v_fi, v_lo, v_worked, v_late, v_early, v_overtime,
          v_missing, v_hwork, v_status, coalesce(v_src, '{}'), true, now())
  ON CONFLICT (employee_id, att_date) DO UPDATE
     SET office_id          = EXCLUDED.office_id,
         shift_id           = EXCLUDED.shift_id,
         first_in           = EXCLUDED.first_in,
         last_out           = EXCLUDED.last_out,
         worked_minutes     = EXCLUDED.worked_minutes,
         late_minutes       = EXCLUDED.late_minutes,
         early_exit_minutes = EXCLUDED.early_exit_minutes,
         overtime_minutes   = EXCLUDED.overtime_minutes,
         missing_out        = EXCLUDED.missing_out,
         holiday_work       = EXCLUDED.holiday_work,
         day_status         = EXCLUDED.day_status,
         sources            = EXCLUDED.sources,
         is_manual          = true,
         processed_at       = EXCLUDED.processed_at;
  RETURN NULL;
END
$$;

CREATE TRIGGER trg_40_attendance_correction_apply AFTER UPDATE ON hr.attendance_corrections
  FOR EACH ROW WHEN (OLD.status = 'submitted' AND NEW.status = 'approved')
  EXECUTE FUNCTION hr.apply_attendance_correction();

-- =====================================================================================
-- G. Views (RLS applies through security_invoker)
-- =====================================================================================

-- Filter by att_date for one day.
CREATE VIEW hr.v_daily_attendance WITH (security_invoker = true) AS
SELECT ad.att_date,
       ad.employee_id,
       e.employee_no,
       nm.name_en                                       AS employee_name_en,
       ad.office_id,
       o.name_en                                        AS office_name_en,
       (ad.first_in AT TIME ZONE 'Asia/Dhaka')::time    AS in_time,
       (ad.last_out AT TIME ZONE 'Asia/Dhaka')::time    AS out_time,
       ad.sources,
       ad.day_status,
       ad.late_minutes,
       ad.early_exit_minutes,
       ad.overtime_minutes
  FROM hr.attendance_days ad
  JOIN hr.employees e ON e.id = ad.employee_id
  JOIN hr.offices o   ON o.id = ad.office_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = ad.employee_id
        AND nm.effective_from <= ad.att_date
        AND (nm.effective_to IS NULL OR ad.att_date < nm.effective_to);

CREATE VIEW hr.v_late_absent WITH (security_invoker = true) AS
SELECT v.* FROM hr.v_daily_attendance v WHERE v.day_status IN ('late', 'absent');

CREATE VIEW hr.v_early_exit WITH (security_invoker = true) AS
SELECT v.* FROM hr.v_daily_attendance v WHERE v.early_exit_minutes > 0;

-- Per employee and calendar month. office = office of the last processed day of the
-- month. present excludes holiday-work days, which are counted once in days_attended.
-- working_days = processed days that are neither holiday nor weekly_off.
CREATE VIEW hr.v_monthly_attendance WITH (security_invoker = true) AS
SELECT m.year,
       m.month,
       m.employee_id,
       e.employee_no,
       nm.name_en AS employee_name_en,
       m.office_id,
       o.name_en  AS office_name_en,
       m.working_days,
       m.present,
       m.late,
       m.half_day,
       m.absent,
       m.leave,
       m.tour_training_duty,
       m.holiday,
       m.weekly_off,
       m.overtime_minutes,
       m.present + m.late + m.half_day + m.holiday_work_days AS days_attended
  FROM (
    SELECT extract(year FROM ad.att_date)::integer  AS year,
           extract(month FROM ad.att_date)::integer AS month,
           ad.employee_id,
           (array_agg(ad.office_id ORDER BY ad.att_date DESC))[1]                       AS office_id,
           count(*) FILTER (WHERE ad.day_status NOT IN ('holiday', 'weekly_off'))::integer AS working_days,
           count(*) FILTER (WHERE ad.day_status = 'present' AND NOT ad.holiday_work)::integer AS present,
           count(*) FILTER (WHERE ad.day_status = 'late')::integer                      AS late,
           count(*) FILTER (WHERE ad.day_status = 'half_day')::integer                  AS half_day,
           count(*) FILTER (WHERE ad.day_status = 'absent')::integer                    AS absent,
           count(*) FILTER (WHERE ad.day_status = 'leave')::integer                     AS leave,
           count(*) FILTER (WHERE ad.day_status IN ('tour', 'training', 'official_duty'))::integer
                                                                                         AS tour_training_duty,
           count(*) FILTER (WHERE ad.day_status = 'holiday')::integer                   AS holiday,
           count(*) FILTER (WHERE ad.day_status = 'weekly_off')::integer                AS weekly_off,
           count(*) FILTER (WHERE ad.holiday_work)::integer                             AS holiday_work_days,
           coalesce(sum(ad.overtime_minutes), 0)::integer                               AS overtime_minutes
      FROM hr.attendance_days ad
     GROUP BY 1, 2, ad.employee_id
  ) m
  JOIN hr.employees e ON e.id = m.employee_id
  JOIN hr.offices o   ON o.id = m.office_id
  LEFT JOIN hr.employee_names nm
         ON nm.employee_id = m.employee_id
        AND nm.effective_from <= current_date
        AND (nm.effective_to IS NULL OR current_date < nm.effective_to);

-- Unmatched punches: only for users with all-offices scope and view on attendance.
CREATE VIEW hr.v_unmatched_punches WITH (security_invoker = true) AS
SELECT ap.id,
       ap.import_id,
       ap.device_id,
       ap.device_kind,
       ap.enrol_id,
       ap.punched_at,
       (ap.punched_at AT TIME ZONE 'Asia/Dhaka') AS punched_at_local,
       ap.latitude_e6,
       ap.longitude_e6,
       ap.created_at
  FROM hr.attendance_punches ap
 WHERE ap.employee_id IS NULL
   AND hr.has_all_offices()
   AND hr.has_permission('attendance', 'view');

-- =====================================================================================
-- H. Row-level security
-- =====================================================================================

ALTER TABLE hr.shifts                   ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.shifts                   FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.office_shift_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.office_shift_assignments FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_shift_overrides ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_shift_overrides FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.holidays                 ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.holidays                 FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_devices       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_devices       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_device_ids      ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.employee_device_ids      FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_imports       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_imports       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_punches       ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_punches       FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_exemptions    ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_exemptions    FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_days          ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_days          FORCE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_corrections   ENABLE ROW LEVEL SECURITY;
ALTER TABLE hr.attendance_corrections   FORCE ROW LEVEL SECURITY;

CREATE POLICY owner_all ON hr.shifts                   FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.office_shift_assignments FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_shift_overrides FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.holidays                 FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.attendance_devices       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.employee_device_ids      FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.attendance_imports       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.attendance_punches       FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.attendance_exemptions    FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.attendance_days          FOR ALL TO rakub_owner USING (true) WITH CHECK (true);
CREATE POLICY owner_all ON hr.attendance_corrections   FOR ALL TO rakub_owner USING (true) WITH CHECK (true);

-- Shifts, office shift assignments and holidays: readable by everyone signed in;
-- writes need edit on attendance.
CREATE POLICY shifts_select ON hr.shifts FOR SELECT TO rakub_app, rakub_report USING (true);
CREATE POLICY shifts_insert ON hr.shifts FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit')));
CREATE POLICY shifts_update ON hr.shifts FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('attendance', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit')));

CREATE POLICY office_shift_assignments_select ON hr.office_shift_assignments FOR SELECT TO rakub_app, rakub_report
  USING (true);
CREATE POLICY office_shift_assignments_insert ON hr.office_shift_assignments FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit')));
CREATE POLICY office_shift_assignments_update ON hr.office_shift_assignments FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('attendance', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit')));

CREATE POLICY holidays_select ON hr.holidays FOR SELECT TO rakub_app, rakub_report USING (true);
CREATE POLICY holidays_insert ON hr.holidays FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit')));
CREATE POLICY holidays_update ON hr.holidays FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('attendance', 'edit')))
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit')));

-- Employee shift overrides: view and the employee visible, or own rows; writes need
-- edit and the employee visible.
CREATE POLICY employee_shift_overrides_select ON hr.employee_shift_overrides FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('attendance', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY employee_shift_overrides_insert ON hr.employee_shift_overrides FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit')) AND hr.can_see_employee(employee_id));
CREATE POLICY employee_shift_overrides_update ON hr.employee_shift_overrides FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('attendance', 'edit')) AND hr.can_see_employee(employee_id))
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit')) AND hr.can_see_employee(employee_id));

-- Devices: by office scope (no office: all-offices users); writes also need edit.
CREATE POLICY attendance_devices_select ON hr.attendance_devices FOR SELECT TO rakub_app, rakub_report
  USING (CASE WHEN office_id IS NULL THEN (SELECT hr.has_all_offices()) ELSE hr.can_see_office(office_id) END);
CREATE POLICY attendance_devices_insert ON hr.attendance_devices FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit'))
              AND CASE WHEN office_id IS NULL THEN (SELECT hr.has_all_offices()) ELSE hr.can_see_office(office_id) END);
CREATE POLICY attendance_devices_update ON hr.attendance_devices FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('attendance', 'edit'))
         AND CASE WHEN office_id IS NULL THEN (SELECT hr.has_all_offices()) ELSE hr.can_see_office(office_id) END)
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit'))
              AND CASE WHEN office_id IS NULL THEN (SELECT hr.has_all_offices()) ELSE hr.can_see_office(office_id) END);

-- Enrol IDs: the employee visible; writes also need edit.
CREATE POLICY employee_device_ids_select ON hr.employee_device_ids FOR SELECT TO rakub_app, rakub_report
  USING (hr.can_see_employee(employee_id));
CREATE POLICY employee_device_ids_insert ON hr.employee_device_ids FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit')) AND hr.can_see_employee(employee_id));
CREATE POLICY employee_device_ids_update ON hr.employee_device_ids FOR UPDATE TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('attendance', 'edit')) AND hr.can_see_employee(employee_id))
  WITH CHECK ((SELECT hr.has_permission('attendance', 'edit')) AND hr.can_see_employee(employee_id));

-- Imports: view on attendance. No write policy (only hr.import_punches writes).
CREATE POLICY attendance_imports_select ON hr.attendance_imports FOR SELECT TO rakub_app, rakub_report
  USING ((SELECT hr.has_permission('attendance', 'view')));

-- Punches: matched punches as attendance days; unmatched punches only for all-offices
-- users with view. No write policy (only hr.import_punches writes).
CREATE POLICY attendance_punches_select ON hr.attendance_punches FOR SELECT TO rakub_app, rakub_report
  USING (CASE WHEN employee_id IS NULL
              THEN (SELECT hr.has_all_offices()) AND (SELECT hr.has_permission('attendance', 'view'))
              ELSE ((SELECT hr.has_permission('attendance', 'view')) AND hr.can_see_employee(employee_id))
                   OR employee_id = (SELECT hr.current_employee_id())
         END);

-- Attendance days: view and the employee visible, or own rows. No write policy (only
-- hr.process_attendance and the correction approval write).
CREATE POLICY attendance_days_select ON hr.attendance_days FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('attendance', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));

-- Exemptions: read as attendance days; insert needs create, update create, edit or
-- approve, both with the employee visible (the trigger decides which step each may take).
CREATE POLICY attendance_exemptions_select ON hr.attendance_exemptions FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('attendance', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY attendance_exemptions_insert ON hr.attendance_exemptions FOR INSERT TO rakub_app, rakub_report
  WITH CHECK ((SELECT hr.has_permission('attendance', 'create')) AND hr.can_see_employee(employee_id));
CREATE POLICY attendance_exemptions_update ON hr.attendance_exemptions FOR UPDATE TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('attendance', 'create')) OR (SELECT hr.has_permission('attendance', 'edit'))
          OR (SELECT hr.has_permission('attendance', 'approve')))
         AND hr.can_see_employee(employee_id))
  WITH CHECK (((SELECT hr.has_permission('attendance', 'create')) OR (SELECT hr.has_permission('attendance', 'edit'))
               OR (SELECT hr.has_permission('attendance', 'approve')))
              AND hr.can_see_employee(employee_id));

-- Corrections: read as attendance days; insert by the employee themself or with edit
-- and the employee visible; update by the employee themself (withdraw) or with edit or
-- approve and the employee visible (the trigger decides which step each may take).
CREATE POLICY attendance_corrections_select ON hr.attendance_corrections FOR SELECT TO rakub_app, rakub_report
  USING (((SELECT hr.has_permission('attendance', 'view')) AND hr.can_see_employee(employee_id))
         OR employee_id = (SELECT hr.current_employee_id()));
CREATE POLICY attendance_corrections_insert ON hr.attendance_corrections FOR INSERT TO rakub_app, rakub_report
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR ((SELECT hr.has_permission('attendance', 'edit')) AND hr.can_see_employee(employee_id)));
CREATE POLICY attendance_corrections_update ON hr.attendance_corrections FOR UPDATE TO rakub_app, rakub_report
  USING (employee_id = (SELECT hr.current_employee_id())
         OR (((SELECT hr.has_permission('attendance', 'edit')) OR (SELECT hr.has_permission('attendance', 'approve')))
             AND hr.can_see_employee(employee_id)))
  WITH CHECK (employee_id = (SELECT hr.current_employee_id())
              OR (((SELECT hr.has_permission('attendance', 'edit')) OR (SELECT hr.has_permission('attendance', 'approve')))
                  AND hr.can_see_employee(employee_id)));

-- =====================================================================================
-- Grants
-- =====================================================================================

-- Punches are read-only for rakub_app (inserts only through hr.import_punches).
REVOKE INSERT, UPDATE ON hr.attendance_punches FROM rakub_app;

-- Default privileges gave rakub_app INSERT and UPDATE on the views too; they are read-only.
REVOKE INSERT, UPDATE ON hr.v_daily_attendance, hr.v_late_absent, hr.v_early_exit,
                         hr.v_monthly_attendance, hr.v_unmatched_punches FROM rakub_app;
GRANT SELECT ON hr.v_daily_attendance, hr.v_late_absent, hr.v_early_exit,
                hr.v_monthly_attendance, hr.v_unmatched_punches TO rakub_app, rakub_report;

GRANT EXECUTE ON FUNCTION hr.is_weekly_off(date)                        TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.is_holiday(uuid, date)                     TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.shift_for(uuid, date)                      TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.distance_m(integer, integer, integer, integer) TO rakub_app, rakub_report;
GRANT EXECUTE ON FUNCTION hr.import_punches(text, text, jsonb)          TO rakub_app;
GRANT EXECUTE ON FUNCTION hr.process_attendance(date, uuid)             TO rakub_app;
-- Trigger functions: no grants.

SELECT hr.assert_rls_conventions();

COMMIT;
