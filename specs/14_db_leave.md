# 14 - Leave account management (M14)

Purpose
Keep every employee's leave account as a ledger, accrue earned and casual leave by
rule, handle leave applications and approvals with balance and rule checks, support
cancellation and curtailment, PRL leave and encashment, and feed approved leave into
attendance and payroll.

Scope
Exactly these files:
1. db/migrations/014_leave.sql - everything in Contract; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/014_leave.sql - parameters, and day_count_rule values for the seeded leave
   types. Safe to run twice.
3. db/seed/sample/114_sample_leave.sql - SAMPLE opening balances, applications in
   several statuses and one encashment. Safe to run twice.
4. db/tests/t115..t124 - one file per acceptance criterion.
No payroll deduction itself (step 21), no PRL benefits payment (step 19).

Contract
All tables: uuid id PK, created_at, updated_at where rows change, standard triggers,
default privileges (no DELETE), RLS per CLAUDE.md. Resource: leave. Days are
INTEGER x100 in columns ending _x100. Money in poisha.

Parameters (functional, effective 2000-01-01): leave_encashment_max_days = 540,
leave_encashment_divisor_days = 30.

A. Leave type changes
  ALTER hr.leave_types ADD day_count_rule TEXT NOT NULL DEFAULT 'calendar'
  CHECK (day_count_rule IN ('calendar','working')),
  ADD has_balance BOOLEAN NOT NULL DEFAULT false.
  Seed: casual -> working, has_balance; earned_full and half_average -> has_balance.
  hr.leave_days_x100(p_employee_id uuid, p_leave_type_id uuid, p_from DATE, p_to DATE)
  RETURNS INTEGER - calendar days, or for 'working' the days that are neither weekly
  off nor holiday for the employee's posting office (hr.is_weekly_off, hr.is_holiday),
  x100.

B. Ledger
  hr.leave_ledger: employee_id NOT NULL, leave_type_id NOT NULL, entry_date DATE NOT NULL,
  entry_kind TEXT NOT NULL CHECK (entry_kind IN ('opening','accrual','taken',
     'encashed','lapsed','adjustment','reversal')),
  entry_side TEXT NOT NULL CHECK (entry_side IN ('credit','debit')),
  days_x100 INTEGER NOT NULL CHECK (days_x100 > 0),
  period_key TEXT NULL (e.g. '2026-11' for a monthly accrual, '2026' for casual year),
  application_id uuid NULL, encashment_id uuid NULL, remarks TEXT NULL,
  created_by uuid NOT NULL DEFAULT hr.current_user_id().
  UNIQUE (employee_id, leave_type_id, entry_kind, period_key) WHERE period_key IS NOT NULL.
  Ledger rows are never updated or deleted (UPDATE rejected by trigger); corrections are
  'adjustment' or 'reversal' rows. 'opening' and 'adjustment' need leave 'approve'
  and a remarks text. Only has_balance types may have ledger rows.
  hr.leave_balance_x100(p_employee_id uuid, p_leave_type_id uuid, p_as_of DATE DEFAULT
  current_date) RETURNS INTEGER - credits minus debits with entry_date <= p_as_of.

C. Accrual
  hr.run_leave_accrual(p_month DATE) RETURNS TABLE (employee_id, leave_code,
  duty_days INTEGER, credited_x100 INTEGER) - p_month is the first of a month that has
  ended. For each employee with status kind 'active' or 'suspended' at any time in the
  month: duty_days = days in the month on which the employee had a posting and status
  kind active or suspended, minus days covered by approved leave of any type.
  Credits per leave type with accrual_rule 'per_duty_days': duty_days x 100 /
  accrual_divisor, rounded half up, entry_date = last day of the month, period_key
  'YYYY-MM'. Skips a type if max_balance_days would be exceeded (credit only up to the
  cap). Idempotent (period_key unique). Needs leave 'edit'. SECURITY DEFINER, checks
  permission first.
  hr.run_casual_leave_year(p_year SMALLINT) RETURNS TABLE (employee_id, credited_x100,
  lapsed_x100) - for each employee active on Jan 1 of p_year: lapse the remaining
  balance of every 'per_calendar_year' type for p_year - 1 (entry_date Dec 31,
  period_key 'YYYY-1 lapse'), then credit annual_quota_days x 100 on Jan 1 (period_key
  'YYYY'). For an employee who joins during the year, hr.credit_casual_on_joining
  (p_employee_id) credits annual_quota_days x remaining full months / 12 (rounded
  down to whole days) and is called by the appointment joining side effect from
  step 07 (CREATE OR REPLACE that function to add the call). Idempotent.

D. Applications
  hr.leave_applications: employee_id NOT NULL, leave_type_id NOT NULL,
  from_date DATE NOT NULL, to_date DATE NOT NULL CHECK (to_date >= from_date),
  days_x100 INTEGER NOT NULL (set by trigger with hr.leave_days_x100),
  reason TEXT NOT NULL, leave_address TEXT NULL,
  charge_given_to uuid NULL -> hr.employees, certificate_document_id uuid NULL,
  status TEXT NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted','recommended',
     'approved','rejected','cancelled','withdrawn','curtailed')),
  submitted_by uuid NOT NULL DEFAULT hr.current_user_id(),
  recommended_by uuid NULL, approved_by uuid NULL, decided_at timestamptz NULL,
  decision_note TEXT NULL, rejoined_on DATE NULL.
  EXCLUDE: applications of the same employee in status submitted, recommended or
  approved never overlap in dates.
  Transitions: submitted->recommended, submitted->approved, recommended->approved,
  submitted->rejected, recommended->rejected, submitted->withdrawn,
  recommended->withdrawn, approved->cancelled (only before from_date),
  approved->curtailed (rejoined_on between from_date + 1 and to_date).
  Rules on submit: gender_rule; needs_certificate -> certificate_document_id;
  max_days_per_spell; max_times_in_service counts earlier approved/curtailed
  applications of that type; charge_given_to <> employee.
  On approve (leave 'approve', not submitted_by, employee visible): for has_balance
  types the balance on from_date must be >= days_x100, then a 'taken' debit
  (entry_date = from_date). PRL type: from_date must be the employee's prl_start_date.
  On cancel: a 'reversal' credit of days_x100. On curtail: days used =
  leave_days_x100(from_date, rejoined_on - 1); 'reversal' credit of the difference.
  After approve / cancel / curtail: re-run hr.process_attendance for each affected
  date up to today for that employee (through a helper that processes one employee).
  Withdraw only by the employee's own user or submitted_by.

E. Encashment
  hr.leave_encashments: employee_id NOT NULL, leave_type_id NOT NULL (must be
  is_encashable), encash_date DATE NOT NULL, balance_before_x100 INTEGER NOT NULL,
  days_x100 INTEGER NOT NULL CHECK (days_x100 > 0), basic_poisha BIGINT NOT NULL,
  amount_poisha BIGINT NOT NULL,
  status TEXT NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','approved','cancelled')),
  created_by uuid NOT NULL DEFAULT hr.current_user_id(), approved_by uuid NULL,
  approved_at timestamptz NULL.
  hr.propose_leave_encashment(p_employee_id uuid, p_encash_date DATE) RETURNS uuid -
  earned_full balance on the date, days = least(balance, leave_encashment_max_days x 100),
  basic = current basic from hr.pay_on, amount_poisha = basic_poisha x days_x100 /
  (100 x leave_encashment_divisor_days), rounded half up to whole poisha.
  Only one approved encashment per employee per leave type.
  Approve: leave 'approve' by someone other than created_by; writes an 'encashed' debit.

F. Attendance integration
  CREATE OR REPLACE hr.process_attendance: before the existing rule 1, an approved
  leave covering the date (approved, or curtailed with the date before rejoined_on)
  -> day_status 'leave'. Everything else unchanged.

G. Views (security_invoker)
  hr.v_leave_balances: employee, leave type, balance in days as text ('46.00').
  hr.v_leave_applications: register with employee, type, dates, days, status, approver.
  hr.v_leave_history: approved and curtailed leave with pay rule (with / without / half pay).
  hr.v_monthly_unpaid_leave: per employee per month, days of approved leave whose
  pay_rule is 'none' and days whose pay_rule is 'half' (only the days inside the
  month) - payroll reads this.
  hr.v_leave_encashments: register.

H. Access
  Applications, ledger, encashments: SELECT when (leave 'view' and can_see_employee)
  or own rows. An employee may submit and withdraw their own applications without
  leave permissions; recommend needs leave 'edit'; approve needs 'approve'.

Functional rules
- Balances come only from the ledger; the ledger is append-only.
- Every approval, cancellation, curtailment and encashment writes matching ledger rows.
- Accrual and year-end runs are repeatable without duplicates.
- Approved leave always shows as 'leave' in attendance after processing.
- Nothing is deleted.

Edge cases
- Casual leave Thu-Sun (Fri, Sat weekly off) -> 2 working days.
- Earned leave Thu-Sun -> 4 calendar days.
- Approving 10 days of earned leave with 6 days balance -> rejected.
- Overlapping applications -> rejected.
- Maternity for a male employee, or a third maternity -> rejected.
- Medical leave without certificate -> rejected.
- Applicant approves own leave -> rejected.
- Cancelling an approved leave after it has started -> rejected (use curtail).
- Curtailing a 10-day leave on day 4 (rejoined_on = from_date + 3) -> 7 days reversed.
- Accrual for a month not yet ended -> rejected.
- Ledger UPDATE -> rejected.

Non-functional rules
- run_leave_accrual for 5,000 employees for one month in under 5 s.

Acceptance criteria (run as rakub_app; tests build their own data inside
BEGIN ... ROLLBACK; 2026-11-12 is a Thursday)
t115_day_count     Casual 2026-11-12..2026-11-15 = 200; earned same dates = 400; a
                   holiday inside a casual leave is not counted.
t116_el_accrual    A full November on duty credits 273 (30 x 100 / 11 rounded);
                   with 5 days of approved leave credits 227; a second run adds
                   nothing; November 2099 is rejected.
t117_casual_year   run_casual_leave_year(2027) lapses the 2026 remainder and credits
                   2000; a July joiner gets 1000 (6 remaining months); a rerun adds
                   nothing.
t118_apply_approve Submit, the submitter cannot approve, an approver approves, a
                   'taken' debit appears and the balance falls; approval with too
                   little balance fails.
t119_rules         Overlap fails; maternity for a male fails; a third maternity fails;
                   medical without certificate fails.
t120_cancel        Cancelling a future approved leave adds a reversal; cancelling a
                   started one fails; curtailing 10 days on day 4 reverses 700.
t121_attendance    Approved leave days show 'leave' in hr.attendance_days after
                   processing; approving a past leave reprocesses those days.
t122_encashment    Balance 600 days and basic Tk 50,000: proposal gives days 54000 and
                   amount 90000000 poisha (Tk 9,00,000); approval writes an 'encashed'
                   debit; a second approved encashment fails.
t123_access        A self-service user applies for own leave and sees own balance but
                   cannot approve; a zone user sees the zone's applications only.
t124_unpaid        3 days of leave without pay and 2 days of half-pay leave in November
                   appear in v_monthly_unpaid_leave for 2026-11 with 3 and 2.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-13 are applied and tests t01-t114 pass.
- Accrual rules, casual quota, day counting and encashment limits are provisional
  until RAKUB confirms; all are parameters or leave-type data.
- Paying the encashment is step 19 (superannuation); payroll deduction for unpaid
  leave is step 21.
