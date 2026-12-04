# 35 - Generic register API for the remaining design screens

Written by Claude on 2026-11-23 at the user's request ("make all pages of the reference
file work, every option and sub-option"); see the build plan. The user may correct it.

Purpose
Most screens of the design (reference/RAKUB_HRMS_Overview.html, HRMS_TECHNICAL.html) are
registers: a list with search, conditions and sorting; New; View; Edit; status actions;
Print / Export. Database steps 1-23 already hold every table, rule (triggers), report
view and row-level security for them. This step exposes them through one generic,
definition-driven API instead of one hand-written router per screen.

Scope
1. backend/app/services/registers.py - the engine (list, one, create, update, action).
2. backend/app/services/register_defs.py - one definition per screen.
3. backend/app/routers/registers.py and a line in backend/app/main.py.
4. New drop-down lookups in backend/app/services/lookups.py for the masters these screens
   need (leave types, claim types, nominee schemes, courses, loan types, ...).
5. frontend: one RegisterDef per screen (lib/registers/*.ts), wired by design item key.
6. backend/tests/test_b163_registers.py (b163+; b73-b162 belong to specs 36-42).
No new tables or migrations. No change to any database rule.

Contract
GET    /api/v1/registers/{key}                  list pattern (q, f.<field>.<op>, sort, page)
GET    /api/v1/registers/{key}/{id}             one record
POST   /api/v1/registers/{key}                  create (only the definition's create fields)
PATCH  /api/v1/registers/{key}/{id}             {version, ...edit fields}
POST   /api/v1/registers/{key}/{id}/{action}    {version, ...the action's fields}
{key} is the design item key (for example nom.nom). Unknown key -> 404.

Rules
- Each definition names its permission resource (hr.resources); list and one need
  'view', create 'create', edit 'edit', and each action names its own permission.
- Table, column and function names come only from the definitions in the code; every
  value is a bound parameter. Fields not in a definition's allow-list -> 422.
- Every business rule stays in the database (status machines, maker-checker, balances,
  scope); database errors map to 403 / 409 / 422 as everywhere else.
- Every record carries "version" (updated_at); stale versions -> 409.
- Records are never deleted; the design's Delete is a cancel / withdraw / deactivate
  action where the table has one.

Acceptance
- ruff check passes; backend tests b01 to b86 and b163+ pass.
- Every design item listed in lib/modules.ts either has a working screen or is a
  special page (dashboard, payroll, reports, manpower, 3+ years, company, backup).
