# 13 - Attendance (M10)

Purpose
Capture attendance from biometric, smart card, computer login and mobile GPS
sources; apply shifts, weekly offs, holidays and exemptions; produce one daily
attendance row per employee with late, early exit and overtime minutes; allow
approved corrections; and give monthly summaries for payroll and reports.

Scope
Exactly these files:
1. db/migrations/013_attendance.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/013_attendance.sql - parameters, shifts 'general' and 'ramadan'
   (provisional), Bangladesh public holidays for 2026 and 2027 with fixed dates only
   (Independence Day 26 Mar, Bengali New Year 14 Apr, May Day 1 May, Victory Day
   16 Dec, International Mother Language Day 21 Feb, National Mourning Day 15 Aug
   ONLY IF it is still a public holiday in the government list for that year - leave
   it out if unsure, Christmas 25 Dec, Bank Holiday 1 Jul and 31 Dec); moon-dependent
   holidays (Eid, Shab-e-Barat, Ashura, Durga Puja etc.) are NOT seeded - HR enters
   them each year. Safe to run twice.
3. db/seed/sample/113_sample_attendance.sql - SAMPLE devices, device IDs and two
   weeks of punches for sample employees, then processed days. Safe to run twice.
4. db/tests/t105..t114 - one file per acceptance criterion.
No leave (step 14), no payroll (step 21).

Contract
All tables: uuid id PK unless stated, created_at, updated_at where rows change,
standard triggers (audit trigger NOT attached to hr.attendance_punches - too high
volume; imports are logged instead), default privileges (no DELETE), RLS per
CLAUDE.md. Resource: attendance. All clock times are interpreted in Asia/Dhaka.

Parameters (functional, effective 2000-01-01): weekly_off_days = 'fri,sat' (text),
overtime_after_minutes = 30, gps_radius_m = 300, attendance_min_minutes_half_day = 240.

A. Shifts and calendar
  hr.shifts (master): shift_code TEXT UNIQUE NOT NULL, name_en TEXT NOT NULL,
  start_time TIME NOT NULL, end_time TIME NOT NULL CHECK (end_time > start_time),
  late_grace_minutes SMALLINT NOT NULL DEFAULT 15, early_grace_minutes SMALLINT NOT NULL DEFAULT 0,
  is_provisional BOOLEAN NOT NULL DEFAULT false.
  Seed: general 09:00-17:00 grace 15/0; ramadan 09:00-15:30 grace 15/0 (provisional).
  hr.office_shift_assignments: office_id, shift_id, effective_from, effective_to;
  EXCLUDE overlap per office.
  hr.employee_shift_overrides: employee_id, shift_id, effective_from, effective_to,
  reason TEXT NOT NULL; EXCLUDE overlap per employee.
  hr.shift_for(p_employee_id uuid, p_date DATE) RETURNS hr.shifts - employee override,
  else the posting office's assignment, else 'general'.
  hr.holidays: holiday_date DATE NOT NULL, name_en TEXT NOT NULL, name_bn TEXT NULL,
  holiday_kind TEXT NOT NULL CHECK (holiday_kind IN ('public','bank','optional','special')),
  office_id uuid NULL -> hr.offices (NULL = every office),
  UNIQUE NULLS NOT DISTINCT (holiday_date, office_id).
  hr.is_weekly_off(p_date DATE) RETURNS BOOLEAN from weekly_off_days.
  hr.is_holiday(p_office_id uuid, p_date DATE) RETURNS BOOLEAN - a row for that office
  or for any ancestor office, or for NULL (all offices).
  ALTER hr.offices ADD latitude_e6 INTEGER NULL CHECK (BETWEEN -90000000 AND 90000000),
  longitude_e6 INTEGER NULL CHECK (BETWEEN -180000000 AND 180000000).

B. Devices and IDs
  hr.attendance_devices: device_code TEXT UNIQUE NOT NULL, device_kind TEXT NOT NULL
  CHECK (device_kind IN ('biometric','smart_card','computer_login','mobile_gps')),
  office_id uuid NULL -> hr.offices (NULL for mobile_gps), serial_no TEXT NULL,
  ip_address TEXT NULL, last_sync_at timestamptz NULL, is_active BOOLEAN NOT NULL DEFAULT true.
  hr.employee_device_ids: employee_id NOT NULL, device_kind (same list),
  enrol_id TEXT NOT NULL, valid_from DATE NOT NULL DEFAULT current_date, valid_to DATE NULL,
  UNIQUE (device_kind, enrol_id) - an enrol ID is never reused.

C. Punch import
  hr.attendance_imports: source TEXT NOT NULL, file_name TEXT NULL,
  rows_total, rows_inserted, rows_duplicate, rows_unmatched, rows_invalid INTEGER NOT NULL,
  imported_by uuid NULL, imported_at timestamptz NOT NULL DEFAULT now().
  hr.attendance_punches: id BIGINT GENERATED ALWAYS AS IDENTITY PK,
  import_id uuid NOT NULL -> hr.attendance_imports, device_id uuid NULL,
  device_kind TEXT NOT NULL, enrol_id TEXT NOT NULL, employee_id uuid NULL,
  punched_at timestamptz NOT NULL,
  latitude_e6 INTEGER NULL, longitude_e6 INTEGER NULL, accuracy_m INTEGER NULL,
  is_valid BOOLEAN NOT NULL DEFAULT true, invalid_reason TEXT NULL,
  created_at. UNIQUE (device_kind, enrol_id, punched_at).
  Indexes: (employee_id, punched_at); BRIN on punched_at.
  rakub_app: SELECT only (inserts only through the function below).
  hr.import_punches(p_source TEXT, p_file_name TEXT, p_rows jsonb) RETURNS uuid -
  SECURITY DEFINER; caller needs attendance 'create'. p_rows is an array of
  {device_code?, device_kind, enrol_id, punched_at, lat_e6?, lon_e6?, accuracy_m?}.
  Resolves employee_id through hr.employee_device_ids valid on the punch date
  (unmatched rows are stored with employee_id NULL and counted); skips exact
  duplicates (counted); for mobile_gps, is_valid = false with reason 'outside office
  radius' when the distance to the employee's posted office exceeds gps_radius_m, or
  'no office location' when the office has no coordinates; updates the device's
  last_sync_at. Returns the import id.
  hr.distance_m(lat1_e6, lon1_e6, lat2_e6, lon2_e6) RETURNS INTEGER (haversine; float
  allowed here because it is not money).

D. Exemptions
  hr.attendance_exemptions: employee_id NOT NULL, exemption_kind TEXT NOT NULL CHECK
  (exemption_kind IN ('tour','training','official_duty','other')),
  from_date DATE NOT NULL, to_date DATE NOT NULL CHECK (to_date >= from_date),
  order_no TEXT NULL, reason TEXT NOT NULL, approved_by uuid NULL, approved_at timestamptz NULL.
  Only approved exemptions count; approving needs attendance 'approve' by someone
  other than the creator (created_by column as in step 07).

E. Daily attendance
  hr.attendance_days: employee_id NOT NULL, att_date DATE NOT NULL, office_id uuid NOT NULL,
  shift_id uuid NOT NULL, first_in timestamptz NULL, last_out timestamptz NULL,
  worked_minutes INTEGER NOT NULL DEFAULT 0, late_minutes INTEGER NOT NULL DEFAULT 0,
  early_exit_minutes INTEGER NOT NULL DEFAULT 0, overtime_minutes INTEGER NOT NULL DEFAULT 0,
  missing_out BOOLEAN NOT NULL DEFAULT false, holiday_work BOOLEAN NOT NULL DEFAULT false,
  day_status TEXT NOT NULL CHECK (day_status IN ('present','late','half_day','absent',
     'leave','tour','training','official_duty','holiday','weekly_off')),
  sources TEXT[] NOT NULL DEFAULT '{}', is_manual BOOLEAN NOT NULL DEFAULT false,
  processed_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (employee_id, att_date). Index (office_id, att_date), (att_date, day_status).
  hr.process_attendance(p_date DATE, p_office_id uuid DEFAULT NULL) RETURNS INTEGER -
  SECURITY DEFINER; caller needs attendance 'edit' and the office in scope (or
  all_offices when p_office_id is NULL). For every employee with a posting valid on
  p_date (in that office tree when given) and status kind 'active' or 'suspended',
  upsert one row, leaving rows with is_manual = true untouched. Rules, in order:
   1. approved exemption covering the date -> tour / training / official_duty.
   2. holiday or weekly off with no valid punch -> holiday / weekly_off.
   3. holiday or weekly off with punches -> 'present', holiday_work = true,
      overtime_minutes = worked_minutes.
   4. no valid punch -> 'absent'.
   5. otherwise first_in = earliest valid punch, last_out = latest valid punch if it
      differs from first_in (else NULL and missing_out = true);
      worked_minutes = last_out - first_in (0 when missing_out);
      late_minutes = minutes from shift start to first_in when first_in is later than
      start + late_grace_minutes, else 0;
      early_exit_minutes = minutes from last_out to shift end when last_out is earlier
      than end - early_grace_minutes, else 0;
      overtime_minutes = minutes after shift end when that is >=
      overtime_after_minutes, else 0;
      day_status = 'half_day' if worked_minutes < attendance_min_minutes_half_day and
      not missing_out; else 'late' if late_minutes > 0; else 'present'.
  Returns rows written.

F. Corrections
  hr.attendance_corrections: employee_id NOT NULL, att_date DATE NOT NULL,
  requested_in TIME NULL, requested_out TIME NULL, requested_status TEXT NULL (same list
  as day_status), reason TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','approved','rejected','withdrawn')),
  submitted_by uuid NOT NULL DEFAULT hr.current_user_id(), decided_by uuid NULL,
  decided_at timestamptz NULL, decision_note TEXT NULL.
  Employees can submit for themselves; HR with attendance 'edit' for others.
  Approve/reject needs attendance 'approve', a user other than submitted_by, and the
  employee visible. On approve: the attendance_days row is recomputed with the
  requested times (as if punched) or set to requested_status, is_manual = true.
  Final statuses never change.

G. Views (security_invoker)
  hr.v_daily_attendance (one day, all employees in scope with name, office, in, out,
  sources, status, late, early, overtime); hr.v_late_absent; hr.v_early_exit;
  hr.v_monthly_attendance(year, month, employee, office, working_days, present, late,
  half_day, absent, leave, tour_training_duty, holiday, weekly_off, overtime_minutes,
  days_attended = present + late + half_day + holiday_work days);
  hr.v_unmatched_punches (all_offices users only).

H. Access
  attendance_days, corrections, exemptions: SELECT when can_see_employee(employee_id)
  and attendance 'view', or own rows. Punches: SELECT when employee_id is visible as
  above; unmatched punches only for has_all_offices() with attendance 'view'.
  Devices and device IDs: devices by can_see_office(office_id) (NULL office: all_offices);
  device IDs by can_see_employee. Shifts, holidays: readable by all signed-in roles;
  writes need attendance 'edit'.

Functional rules
- Raw punches are never changed or deleted; corrections never touch punches.
- Re-processing a day gives the same result and never overwrites manual rows.
- All times are compared in Asia/Dhaka local time.
- GPS coordinates are integers (micro-degrees); distance uses float only internally.

Edge cases
- The same punch imported twice -> one row, counted as duplicate.
- An unknown enrol ID -> stored unmatched and counted.
- GPS punch 500 m from the office -> invalid, 'outside office radius'.
- In 09:10 -> present (within grace); in 09:20 -> late 20.
- Out 16:30 -> early exit 30; out 17:20 -> overtime 0; out 18:00 -> overtime 60.
- Only one punch -> missing_out true, worked 0, status by the late rule.
- Holiday on Friday with punches 10:00-14:00 -> present, holiday_work, overtime 240.
- An office-specific holiday applies to that office and its branches only.
- Employee approves their own correction -> rejected.

Non-functional rules
- hr.process_attendance for 5,000 employees for one day finishes in under 5 s.
- hr.import_punches of 10,000 rows finishes in under 5 s.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; use fixed weekdays: 2026-11-10 is a Tuesday, 2026-11-13 a Friday)
t105_calendar      shift_for returns the employee override over the office shift;
                   overlapping office shift rows fail; an office holiday applies to
                   its branches and not to another zone; Friday is weekly off.
t106_device_ids    Reusing an enrol ID fails; import resolves a known ID and stores an
                   unknown one unmatched.
t107_import        Importing the same 3 punches twice gives rows_inserted 3 then
                   rows_duplicate 3; import needs attendance 'create'.
t108_gps           A punch 100 m from the office is valid; 500 m is invalid with
                   'outside office radius'; an office without coordinates gives
                   'no office location'.
t109_day_rules     On Tuesday: 09:10-17:05 present; 09:20-17:00 late 20; 09:00-16:30
                   early 30; 09:00-17:20 overtime 0; 09:00-18:00 overtime 60; a
                   single punch gives missing_out; 09:00-12:00 is half_day.
t110_absent_off    No punch on Tuesday -> absent; Friday -> weekly_off; a holiday ->
                   holiday; Friday with punches 10:00-14:00 -> present, holiday_work,
                   overtime 240; reprocessing gives identical rows.
t111_exemption     An approved tour gives 'tour' with no punches; an unapproved one
                   does not; the creator cannot approve it.
t112_corrections   An employee submits a correction for a missing out-punch; they
                   cannot approve it; a supervisor approves; the day becomes manual
                   with the requested time; reprocessing keeps it.
t113_access        A zone user sees attendance days of the zone only; a self-service
                   user sees only their own; a branch user cannot see unmatched punches.
t114_scale         Generate 5,000 employees with 2 punches each for one Tuesday;
                   process_attendance runs in under 5 s and v_monthly_attendance
                   gives correct counts for one employee across a test week. Print the
                   timing.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-12 are applied and tests t01-t104 pass.
- Leave days are added to processing in step 14.
- Reading data from the physical devices is backend work; it calls hr.import_punches.
- The backend scheduler runs process_attendance for yesterday each night and again
  after late imports.
