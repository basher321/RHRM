# RAKUB HR Payroll - database summary

State of `rakub_hr_dev` on 2026-11-15, read as `rakub_app` with read-only queries, and of
the files in `db/migrations/` on branch `step-15-training` (commit `76f56ee`).

## 1. Migrations

19 migrations are applied (`hr.schema_migrations`). `023_reports_final.sql` is in the
repository but is **not applied**: it fails on `hr.show_causes`, which step 17 has not
created yet. There is no migration file for steps 16, 17, 21 or 22.

| File | Spec | Applied (Asia/Dhaka) | What it adds |
|---|---|---|---|
| `001_foundation.sql` | 01 | 2026-11-12 23:30 | Schemas `hr` and `audit`, extensions, privileges, migration log, audit trail, system parameters, number sequences, shared helpers |
| `002_organisation.sql` | 02 | 2026-11-13 00:07 | Bangladesh geography, the RAKUB office hierarchy and departments |
| `003_masters.sql` | 03 | 2026-11-14 08:48 | Masters: pay scales, grades and steps, designations, posts, classes, statuses, quota types, religions, leave types |
| `004_masters_trim.sql` | 03 | 2026-11-14 09:02 | Removes objects 003 added beyond spec 03 (code-rename guard); no table or data dropped |
| `005_security.sql` | 04 | 2026-11-14 09:29 | Users, roles, permissions, field rules, data scope, menus, sessions, login lockout, password history, maker-checker approvals |
| `006_employee_core.sql` | 05 | 2026-11-14 09:58 | Employee record (M01): dated names, addresses, postings, status, class; quotas; documents; encrypted NID / E-TIN with reveal log; PRL dates |
| `007_employee_background.sql` | 06 | 2026-11-14 10:20 | Education, banking diplomas, professional degrees, computer courses, prior experience, siblings |
| `008_joining_release.sql` | 07 | 2026-11-14 10:43 | RLS hardening and `hr.assert_rls_conventions()`; appointments, transfer and promotion orders, charge handovers |
| `009_service_book.sql` | 08 | 2026-11-14 11:02 | Posting nature; suspensions, charge sheets, punishments, separations; PRL/retirement job; legacy entries; service book |
| `010_transfer_promotion_manpower.sql` | 09 | 2026-11-14 17:36 | Sanctioned posts and manpower; transfer and stay requests; long stay; promotion cycles, candidates, seniority; statements |
| `011_acr.sql` | 10 | 2026-11-14 18:29 | ACR / APA (M07): form templates, score bands, ACR workflow, marks, rater changes, promotion feed |
| `012_nominees.sql` | 11 | 2026-11-14 21:41 | Nominees (M08): schemes, dated declarations with verification, nominees with shares, encrypted nominee IDs |
| `013_pay_fixation.sql` | 12 | 2026-11-14 21:41 | Pay fixation (M09): dated pay history, increment and pay-scale batches, proposals, current pay, due increments |
| `014_attendance.sql` | 13 | 2026-11-14 22:18 | Attendance (M10): shifts, holidays, devices, punch import, exemptions, daily processing, corrections, monthly summary |
| `015_leave.sql` | 14 | 2026-11-14 23:10 | Leave (M14): append-only ledger, day counting, accrual, casual year-end, applications, encashment, unpaid-leave feed |
| `016_training.sql` | 15 | 2026-11-14 23:10 | Training (M11): institutes, courses, calendar, batches and orders, requisitions, nominations, certificates, feedback |
| `018_provident_fund.sql` | 18 | 2026-11-15 08:53 | Provident fund (M16-M18): accounts, rates, branch charts, ledger, liens, interest run, advances, final settlement |
| `019_superannuation_welfare.sql` | 19 | 2026-11-15 08:53 | Superannuation (M19): PRL sanction, encashment payment, pension slabs, retirement cases; welfare fund (M20) |
| `020_loans.sql` | 20 | 2026-11-15 09:18 | Loans (M21): loan types, applications, sanction, disbursement, ledger, interest, repayment, retirement link |
| `023_reports_final.sql` | 23 | **not applied** | Authorised signatures, report catalogue, report views, ad-hoc reports, report run log, `hr.database_health()` |

Not yet built: step 16 (medical claims, rewards), step 17 (complaints, audit observations),
step 21 (payroll engine), step 22 (salary, bonuses, income tax).

## 2. Schema objects by area

Counts of `CREATE` statements in each migration file (a `CREATE OR REPLACE` of an earlier
object is listed under "replaces", not counted again). The Triggers column counts only
explicit `CREATE TRIGGER` statements. The standard `updated_at` and audit triggers come
from `hr.attach_standard_triggers(...)` calls and are not in it.

| Area (module) | Migration | Tables | Views | Functions | Triggers | Replaces |
|---|---|---:|---:|---:|---:|---:|
| Foundation | 001 | 4 | 0 | 9 | 0 | 0 |
| Organisation | 002 | 5 | 1 | 6 | 2 | 0 |
| Masters | 003 | 10 | 1 | 2 | 8 | 0 |
| Masters (trim) | 004 | 0 | 0 | 0 | 0 | 1 |
| Security | 005 | 12 | 0 | 15 | 4 | 1 |
| Employee record (M01) | 006 | 9 | 1 | 11 | 6 | 0 |
| Employee background (M01) | 007 | 8 | 2 | 4 | 2 | 0 |
| Joining and release (M02) | 008 | 4 | 1 | 12 | 17 | 0 |
| Service book (M03) | 009 | 5 | 1 | 12 | 18 | 3 |
| Transfer, promotion, manpower (M04-M06) | 010 | 4 | 5 | 13 | 5 | 0 |
| ACR / APA (M07) | 011 | 6 | 5 | 9 | 4 | 1 |
| Nominees (M08) | 012 | 3 | 2 | 7 | 3 | 0 |
| Pay fixation (M09) | 013 | 3 | 4 | 11 | 5 | 2 |
| Attendance (M10) | 014 | 11 | 5 | 9 | 3 | 0 |
| Leave (M14) | 015 | 3 | 5 | 13 | 5 | 2 |
| Training (M11) | 016 | 9 | 4 | 11 | 8 | 1 |
| Provident fund (M16-M18) | 018 | 11 | 5 | 21 | 14 | 0 |
| Superannuation, welfare (M19-M20) | 019 | 9 | 6 | 16 | 12 | 1 |
| Loans (M21) | 020 | 4 | 3 | 11 | 7 | 1 |
| **Applied total (001-020)** | | **120** | **51** | **192** | **116** | |
| Reports (M26) - not applied | 023 | 6 | 31 | 20 | 6 | 1 |

What exists in the database today (from `pg_catalog`, excluding extension members):

| Schema | Tables | Views | Functions | Sequences |
|---|---:|---:|---:|---:|
| `hr` | 119 | 50 | 190 | 3 |
| `audit` | 1 | 0 | 1 | 1 |

The file and database counts agree. The 51 views in the files are 50 views because 013
redefines `hr.v_service_book`. The 192 functions are 191 because 004 removed
`hr.prevent_code_change()`.

The 255 functions that pgcrypto, pg_trgm and btree_gist installed in schema `hr` are
not counted above.

Other totals in `hr` and `audit`: 337 user triggers (explicit plus standard), 343 RLS
policies, and 91 tables with row-level security.

## 3. Parameters to confirm with RAKUB

`hr.system_parameters` has no `is_provisional` column, so the parameters to confirm are
the 12 rows whose description says "CONFIRM WITH RAKUB" (all effective 2000-01-01):

| Parameter | Category | Type | Value | Meaning |
|---|---|---|---|---|
| `retirement_age_years` | functional | integer | 59 | Age at which an employee retires |
| `prl_months` | functional | integer | 12 | Length of post-retirement leave (PRL) in months |
| `pf_interest_rate_bps` | financial | bps | 1300 | Annual interest rate credited to PF balances |
| `pf_interest_balance_bps` | financial | bps | 1300 | PF interest on the opening balance of the fiscal year |
| `pf_interest_jul_dec_bps` | financial | bps | 920 | PF interest on July-December subscriptions |
| `pf_interest_jan_jun_bps` | financial | bps | 277 | PF interest on January-June subscriptions |
| `pf_refundable_max_installments` | financial | integer | 48 | Maximum installments for a refundable PF advance |
| `pf_max_open_refundable` | financial | integer | 1 | Refundable PF advances open at once per account |
| `pension_commutation_bps` | financial | bps | 5000 | Share of the gross pension that is commuted |
| `gratuity_per_taka` | financial | integer | 230 | Gratuity paid per taka of commuted pension |
| `pension_medical_allowance_poisha` | financial | poisha | 250000 | Monthly medical allowance of a pensioner (Tk 2,500) |
| `prl_sanction_window_months` | financial | integer | 6 | Months before PRL start a PRL sanction may be despatched |

`retirement_age_years`, `prl_months` and `pf_interest_rate_bps` are marked "placeholder:
CONFIRM WITH RAKUB" (step 01); the other nine come from steps 18 and 19.

Not yet in the database (their seed files are not applied):
- `probation_months` = 12 (step 23 seed, CONFIRM WITH RAKUB).
- `lunch_subsidy_per_day_poisha` = 20000 (step 22, provisional; no seed file written).

`is_provisional` exists on five master tables instead. Rows marked provisional today:

| Table | Provisional rows | All rows |
|---|---:|---:|
| `hr.acr_form_templates` | 9 | 9 |
| `hr.loan_types` | 4 | 4 |
| `hr.pension_service_slabs` | 1 | 1 |
| `hr.shifts` | 1 | 2 |
| `hr.welfare_schemes` | 9 | 9 |

Related flags not listed here: `designations.grade_confirmed`, `pay_grades.steps_verified`
and `leave_types.rules_confirmed`.

## 4. `hr.database_health()`

**No result.** `hr.database_health()` does not exist in the database: it is created by
`023_reports_final.sql`, which is not applied. As written it is also owner-only, so
`rakub_app` could not call it.

For reference only - this is not the function's output - read-only catalog queries run
on 2026-11-15 for three of its checks gave:
- **FK columns indexed:** every foreign key in `hr` and `audit` has an index.
- **`created_at`:** `hr.schema_migrations` has no `created_at` column. Spec 01 defines
  it with `applied_at`.
- **`SET search_path`:** every function written for this project has it. The 255
  extension functions in `hr` do not.

As 023 is written, the last two would report `ok = false`.
