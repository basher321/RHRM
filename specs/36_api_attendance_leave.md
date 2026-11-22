# 36 - Attendance (M10) and leave (M14) APIs

Purpose
Expose attendance and leave from database steps 13 and 14: device push of punches with
device keys, self-punch for GPS and computer login, CSV import, processing, views and
reports, exemptions and corrections; leave types, accounts, applications and their
workflow, accrual runs, opening balances, encashment and the leave reports.

Scope
Exactly these files:
1. db/migrations/028_attendance_api_support.sql - Contract A; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/028_attendance_gateway.sql - the service account and its role. Safe to run twice.
3. db/tests/t223..t225.
4. backend/app/security/device_auth.py; backend/app/routers/attendance_setup.py,
   attendance.py, device_push.py, me_attendance.py, leave.py, me_leave.py; matching
   services and schemas.
5. Changes to backend/app/main.py.
6. backend/tests/test_b73 ... test_b86.
No scheduler (later step). No PRL sanction / encashment payment API (step 37).

Contract

A. Database support (migration 028)
  ALTER hr.attendance_devices ADD api_key_hash TEXT NULL UNIQUE (sha256 hex),
  ADD api_key_set_at timestamptz NULL.
  hr.resolve_device_key(p_key_hash TEXT) RETURNS uuid (device id) - SECURITY DEFINER;
  active devices only; updates last_sync_at.
  hr.set_device_key(p_device_id uuid, p_key_hash TEXT) RETURNS void - needs attendance
  'edit' and the device's office in scope (or all_offices for office-less devices).
  hr.self_punch(p_kind TEXT, p_lat_e6 INTEGER, p_lon_e6 INTEGER, p_accuracy_m INTEGER)
  RETURNS TABLE (punch_id BIGINT, is_valid BOOLEAN, invalid_reason TEXT) - SECURITY
  DEFINER; p_kind 'mobile_gps' or 'computer_login'; the employee is
  hr.current_employee_id(); requires an hr.employee_device_ids row of that kind valid
  today; punched_at = now(); for mobile_gps applies the same radius check as
  hr.import_punches (shared internal function); records an hr.attendance_imports row
  with source 'self_punch'. At most one self-punch per employee per minute.
  hr.link_unmatched_punches(p_device_kind TEXT, p_enrol_id TEXT) RETURNS INTEGER -
  SECURITY DEFINER; needs attendance 'edit'; sets employee_id on punches of that kind
  and enrol_id that have employee_id NULL, using hr.employee_device_ids valid on each
  punch date; never touches any other column; writes one audit.log row per call with
  the count. The step 13 trigger that blocks punch updates is changed to allow exactly
  this (employee_id from NULL to a value, nothing else).
  Seed (028): user 'svc_attendance' (is_system, status 'disabled', no password) and role
  'attendance_gateway' (is_system) with attendance view + create only, assigned with
  scope all_offices.
  SQL tests:
  t223_device_key   resolve_device_key returns the device for its key hash and nothing
                    for an inactive device; set_device_key needs the office in scope.
  t224_self_punch   an employee with a mobile_gps ID punches inside the radius (valid) and
                    outside (invalid with reason); without an ID it fails; two within a
                    minute fails.
  t225_link         link_unmatched_punches fills employee_id for matching unmatched rows
                    only and changes nothing else; a direct UPDATE of punched_at still fails.

B. Device push (device_push.py, security/device_auth.py)
  POST /devices/punches with header X-Device-Key and body {rows: [{enrol_id,
  punched_at, lat_e6?, lon_e6?, accuracy_m?}]} (max 5,000 rows): the key is hashed and
  resolved with hr.resolve_device_key; unknown -> 401 'invalid_device_key'; the request
  transaction sets app.user_id to the svc_attendance user, then calls hr.import_punches
  with device_code and device_kind from the device; returns the import counts. This
  route accepts no cookie or session and is exempt from CSRF; a simple per-device limit
  of 60 requests per minute (in memory) returns 429 when exceeded.
  POST /attendance/devices/{id}/rotate-key -> generates a 40-character random key,
  stores its hash with hr.set_device_key, returns the key ONCE.

C. Self-punch (me_attendance.py)
  POST /me/attendance/punch {kind, lat_e6?, lon_e6?, accuracy_m?} -> hr.self_punch;
  returns validity and reason. GET /me/attendance?month= (own days with in / out, status,
  late, early, overtime), GET /me/attendance/summary?month=,
  POST /me/attendance/corrections {att_date, requested_in?, requested_out?,
  requested_status?, reason}, GET /me/attendance/corrections, POST
  /me/attendance/corrections/{id}/withdraw.

D. Attendance setup and import (attendance_setup.py)
  Shifts: list, POST, PATCH. Office shift assignments and employee overrides: list,
  POST, PATCH (close with effective_to). Holidays: list (?year, ?office), POST, PATCH.
  Office coordinates: PUT /offices/{id}/location {latitude_e6, longitude_e6}.
  Devices: list, POST, PATCH, rotate-key (B). Employee device IDs: GET
  /employees/{id}/device-ids, POST, PATCH (valid_to).
  POST /attendance/import (CSV: device_code, enrol_id, punched_at [, lat_e6, lon_e6])
  ?commit=false|true - dry run lists per-row results (would insert, duplicate,
  unmatched, invalid); commit calls hr.import_punches once.
  GET /attendance/unmatched (hr.v_unmatched_punches), POST /attendance/unmatched/link
  {device_kind, enrol_id} -> hr.link_unmatched_punches.

E. Processing and views (attendance.py)
  POST /attendance/process {date, office_id?} -> hr.process_attendance.
  POST /attendance/process-range {from, to, office_id?} (max 31 days; one call per day
  inside one request).
  GET /attendance/daily?date=&office_tree= (hr.v_daily_attendance; also serves 25.j
  access monitoring), GET /attendance/late-absent?date= or ?from=&to=,
  GET /attendance/early-exit?from=&to=&employee_id=, GET /attendance/monthly?year=&month=
  (hr.v_monthly_attendance), GET /attendance/date-range-summary?from=&to=,
  GET /employees/{id}/attendance?from=&to= (single employee daily),
  GET /employees/{id}/punches?from=&to= (multiple log entry).
  Exemptions: list, POST, actions approve (second user), revoke.
  Corrections (HR): GET /attendance/corrections (list pattern), actions approve, reject
  {decision_note}.

F. Leave setup (leave.py)
  GET /leave/types, PATCH /leave/types/{id} (rules; leave 'edit'), POST /leave/types.

G. Leave account and applications (leave.py, me_leave.py)
  GET /employees/{id}/leave-account?as_of= -> per leave type: period of duty (days in
  service in the current accrual period), leave earned (credits), leave at credit
  (balance before the period's debits), leave taken (debits of kind taken), balance - all
  in days as text from the x100 values (M14 a-e).
  GET /employees/{id}/leave-ledger?type= (all ledger rows).
  POST /employees/{id}/leave-ledger/opening and /adjustment {leave_type_id, entry_side,
  days_x100, entry_date, remarks} (leave 'approve').
  Applications: GET /leave/applications (list pattern over hr.v_leave_applications),
  GET /leave/applications/{id}, POST (HR for an employee), actions recommend, approve,
  reject {decision_note}, cancel, curtail {rejoined_on}, withdraw.
  POST /leave/day-count {employee_id, leave_type_id, from, to} -> hr.leave_days_x100 (for
  the form to show the number of days before submitting).
  Runs: POST /leave/accrual {month} -> hr.run_leave_accrual; POST /leave/casual-year
  {year} -> hr.run_casual_leave_year.
  Encashment: POST /employees/{id}/leave-encashments {encash_date} ->
  hr.propose_leave_encashment; actions approve; GET /leave/encashments
  (hr.v_leave_encashments).
  Reports: GET /leave/balances (hr.v_leave_balances), /leave/history (with / without /
  half pay; hr.v_leave_history), /leave/month-wise-privilege?year= (earned leave taken per
  month per employee), /leave/unpaid?month= (hr.v_monthly_unpaid_leave).
  Employee: GET /me/leave/account, GET /me/leave/applications, POST
  /me/leave/applications (own), POST /me/leave/applications/{id}/withdraw,
  GET /me/leave/approvals (applications the user can recommend or approve), with the
  approve / recommend / reject actions available on the same routes as HR when the
  database allows.

H. Backend tests (each builds its own data in a rolled-back transaction)
  test_b73_device_push   a device with a rotated key pushes 3 punches (inserted 3); the same
                         push again gives duplicates 3; a wrong key gives 401; a cookie
                         session on this route is ignored.
  test_b74_rate_limit    61 pushes in a minute from one device give 429 on the last.
  test_b75_self_punch    GPS punch inside and outside the radius via /me; computer_login
                         punch; no ID registered gives the database message.
  test_b76_import_csv    dry run reports insert / duplicate / unmatched per row; commit
                         inserts; the CSV is all-or-nothing on a malformed row.
  test_b77_unmatched     an unmatched enrol ID appears in /attendance/unmatched; after
                         registering the ID and linking, the punches belong to the employee.
  test_b78_process       processing a test Tuesday gives present / late / absent rows as
                         in the step 13 rules; /attendance/daily shows them.
  test_b79_reports       monthly summary, late-absent, early-exit and multiple log entry
                         return the expected rows for test data.
  test_b80_corrections   an employee requests a correction via /me; they cannot approve;
                         a supervisor approves; the day becomes manual.
  test_b81_leave_account the account shows earned, taken and balance matching the ledger.
  test_b82_apply_self    an employee applies via /me (day-count first); overlap gives the
                         database message; another user approves; the balance falls.
  test_b83_cancel_curt   cancel before start reverses; curtail on day 4 reverses the rest.
  test_b84_runs          the accrual run for an ended month credits once (second run adds
                         nothing); a month not ended gives 422.
  test_b85_encashment    a proposal for 600 days balance gives 540 days and the right
                         amount; approval by a second user writes the ledger debit.
  test_b86_scope         a zone user sees only the zone's attendance and applications; a
                         self-service user sees only their own.

Functional rules
- Devices authenticate only with their own key; device requests can only import punches.
- Raw punches never change except filling a missing employee once, logged.
- Leave balances come only from the ledger; every leave action writes ledger rows in the
  database.
- Employees act only on their own punches, corrections and applications.

Non-functional rules
- Device push of 5,000 rows in under 5 s; processing one day for 5,000 employees in
  under 5 s; list pages in under 300 ms.

Acceptance criteria
- db/tools/run_tests.ps1 passes t01 to t225.
- backend/tools/test.ps1 passes b01 to b86; ruff check passes.

Assumptions
- Steps 30-35 are done. Device vendors' software (or a small connector) posts punches
  to /devices/punches; that connector is configured at deployment.
