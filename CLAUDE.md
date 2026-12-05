# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Safety rules (never break these, even if asked in a prompt)

- Never delete, drop or truncate a database, schema or table. Never run DROP, TRUNCATE
  or DELETE without a WHERE clause. If a task seems to need this, stop and ask.
- Never delete folders or many files at once. Never run `rm -rf`, `rmdir /s` or
  `Remove-Item -Recurse`.
- Never run `git push --force`, `git reset --hard` or `git clean -f`.
- Never read, print or change `.env` files, pgpass files, passwords or keys.
- Work only on the local development database `rakub_hr_dev`. Never connect to a
  production server or database.
- Before any command that changes data, files outside this project, or installed
  software, explain what it will do and wait for the user's yes.
- The only code allowed to remove rows from live tables is the archive function
  archive.run_archive(), and only for these log tables: audit.log,
  hr.attendance_punches, hr.login_attempts, hr.report_runs. It copies rows to the
  archive schema first and removes them in the same transaction. Business tables are
  never archived or deleted.
- One exception, approved by the user on 2026-12-04: Claude may remove the sample
  (dummy) data that `db/seed/sample/*.sql` put into `rakub_hr_dev`, and nothing else.
  Each DELETE names the sample rows exactly by their sample keys (codes, numbers, ids
  from those files) in its WHERE clause; never by date range or pattern alone, never a
  table-wide DELETE, never DROP or TRUNCATE. Real data (the legacy import, rows entered
  on screens) and starter data from `db/seed/*.sql` are never removed. Claude shows the
  list of rows to be removed and waits for the user's yes before running it, and does
  it in one transaction.
- Backup scripts may read the database (pg_dump) and copy the file store. They never
  drop, restore over, or overwrite the live database. Restores are done by a DBA
  into a separate database.

## Project status

RAKUB HR Payroll. Early scaffolding: the folders below are the planned layout and may not
exist yet. `requirements.txt` is empty and the repo is not yet under git.

Python 3.12 virtual environment at `.venv/` (Windows layout):
- PowerShell: `.venv\Scripts\Activate.ps1`; Git Bash: `source .venv/Scripts/activate`
- Install deps: `.venv/Scripts/python.exe -m pip install -r requirements.txt`
  (installing packages counts as changing installed software: ask first)

## Product

- One installation for one bank: RAKUB (Rajshahi Krishi Unnayan Bank). No multi-company
  logic and no `tenant_id` anywhere.
- Data access is limited by the office hierarchy: Head Office > Division > Zone > Branch.
- Source requirements: `reference/HRMS_Technical_Specification.docx` and the review page
  `reference/RAKUB_HRMS_Overview.html`. Module codes M01..M26 come from that page.
- Design target: at least 6,000 active employees, 60+ years of history, all branches,
  with no slowdown as data grows.

## Folders and build order

- `db/` PostgreSQL. Built first.
  - `db/bootstrap/` one-time superuser scripts (roles, database). Run by the user, not by Claude.
  - `db/migrations/` numbered files `001_name.sql`, applied in filename order.
  - `db/seed/` sample and starter data. Never inside a migration.
  - `db/tests/` `tNN_name.sql` checks, run as `rakub_app`.
  - `db/tools/` helper scripts (PowerShell).
- `backend/` FastAPI (Python). Built second.
- `frontend/` Next.js (App Router) + TypeScript strict. Built third.
- `specs/` one spec file per step. Never edit a spec unless asked.
- `reference/` source documents. Read only.

Do only what the current spec says. Do not add tables, features, pages or packages
outside its Scope.

## Database conventions

### Schemas
- `hr`: every business table and helper function.
- `audit`: the audit trail only.
- Nothing is created in `public`.

### Money and rates
- Money is a whole number of poisha in a `BIGINT` column ending in `_poisha`
  (1 taka = 100 poisha). Never numeric, decimal, real or float.
- Amounts are zero or positive; direction is a separate column (e.g. `entry_side` 'debit'/'credit').
- Percentages and interest rates are whole basis points in an `INTEGER` column ending in
  `_bps` (13% = 1300; 5% PF contribution = 500).
- Tables holding money also have `currency_code CHAR(3) NOT NULL DEFAULT 'BDT'`.
- Display money as Tk / ৳ with thousands separators.

### Dates and time
- Business dates are `DATE`; events are `timestamptz`; display in Asia/Dhaka.
- Fiscal year runs 1 July to 30 June, stored as the start year in `fiscal_year SMALLINT`
  (2025 = FY 2025-26).
- History that changes over time (name, address, posting, pay, status) is stored as rows
  with `effective_from DATE NOT NULL` and `effective_to DATE NULL` (NULL = current).
  No overlapping periods per employee: enforce with an `EXCLUDE` constraint using
  `btree_gist` and `daterange(effective_from, effective_to, '[)')`.

### Identity and keys
- Primary key is `id uuid DEFAULT gen_random_uuid()`. Exception: very high-volume logs
  (`audit.log`, raw attendance punches) may use `BIGINT GENERATED ALWAYS AS IDENTITY`.
- Natural keys are `UNIQUE` (e.g. `employee_no`, `pf_index_no`).
- People and places carry `name_en TEXT NOT NULL` and `name_bn TEXT` (Bengali, UTF-8).

### Shape
- snake_case; plural table names (`employees`, `offices`).
- Every table has `created_at timestamptz NOT NULL DEFAULT now()`. Mutable tables also
  have `updated_at timestamptz NOT NULL DEFAULT now()`, refreshed by trigger.
- After creating a table, call `hr.attach_standard_triggers('hr.table_name')` to attach
  the `updated_at` and audit triggers.
- Value sets fixed by program logic (status, action, side) are `TEXT` with a `CHECK` list.
  Value sets RAKUB must edit (designations, posts, grades, leave types, districts) are
  master tables.
- Declare and index every foreign key. `ON DELETE RESTRICT` unless the child cannot exist
  without its parent.
- Business records are never hard-deleted: use a status column or `is_active`.

### Migrations
- Each migration runs inside one transaction (`BEGIN ... COMMIT`).
- Schema changes only via a new numbered migration. Never edit or delete an applied migration.

## Security model

- Roles:
  - `rakub_owner` owns every object and runs migrations.
  - `rakub_app` is used by the backend: never an owner or superuser, no CREATE on any
    schema. Gets SELECT, INSERT, UPDATE by default; never DELETE unless a spec says so.
  - `rakub_report` is read-only, for reports.
- The backend sets session values on every request: `app.user_id` (uuid),
  `app.client_ip`, `app.request_id`. Later steps add `app.office_scope`.
- Every change to a business table is written to `audit.log` by trigger. `rakub_app`
  can read `audit.log` but never insert, update or delete it directly.
- Sensitive values (NID number, E-TIN, bank account number) are encrypted with pgcrypto
  in `BYTEA` columns ending in `_enc`. The key comes from the backend via session setting
  `app.enc_key` and is never stored in the database or any file.
- Every RLS policy for normal access is created TO rakub_app, rakub_report - never
  TO PUBLIC. Every table with RLS also gets one policy named owner_all
  FOR ALL TO rakub_owner USING (true) WITH CHECK (true), so trusted SECURITY DEFINER
  functions owned by rakub_owner can work across offices. Such functions must check
  the caller's permissions themselves before changing data.

## Files

- Plain ASCII, or UTF-8 when Bengali text is needed. No byte-order mark.
  (PowerShell 5.1 `Out-File`/`Set-Content` add a BOM or use ANSI: write files with the
  Write/Edit tools instead.)
