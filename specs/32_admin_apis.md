# 32 - Administration APIs

Purpose
Expose the administration data from database steps 02-04 and 06 through safe APIs,
add the Annex-I administration features still missing (personal menus, field help,
required fields, office-level parameters), run maker-checker for configurable
entries, show the audit trail, and set the shared list, search and update pattern
for every later API.

Scope
Exactly these files:
1. db/migrations/025_admin_support.sql - Contract B-DB; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/025_approval_rules.sql - default approval rules (provisional). Safe to run twice.
3. db/tests/t215..t218.
4. backend/app/listing.py, backend/app/updating.py, backend/app/importing.py,
   backend/app/approvals.py (shared helpers).
5. backend/app/routers/admin_org.py, admin_masters.py, admin_users.py,
   admin_roles.py, admin_menus.py, admin_params.py, approvals.py, audit.py;
   matching backend/app/services/*.py and backend/app/schemas/*.py.
6. Changes to backend/app/main.py (register routers).
7. backend/tests/test_b21 ... test_b34.
No employee or module APIs (step 33 onwards).

Contract

A. Shared list pattern (listing.py) - used by every list endpoint from now on
  Query parameters: page (default 1), page_size (default 25, max 200), sort
  (comma list, '-' prefix for descending), q (keyword: ILIKE on the endpoint's declared
  text columns; '*' and '?' are wildcards), and filters as
  f.<field>.<op>=<value> where op is one of eq, ne, lt, le, gt, ge, between (value
  'a,b'), in (comma list), is_null, not_null, like (wildcards), contains, starts_with;
  match=all|any combines filters. Each endpoint declares an allow-list of fields,
  their types (text, int, money, date, bool, uuid) and which are sortable; anything
  else -> 422 'invalid_filter' naming the field or op. SQL is built only with
  psycopg.sql.Identifier for fields and parameters for values.
  Response: {items: [...], page, page_size, total, has_more}.

B. Shared update pattern (updating.py)
  Every record returned by the API includes "version" (its updated_at as ISO text).
  PATCH and status-change requests must send "version"; the UPDATE includes
  WHERE id = ... AND updated_at = version; zero rows -> 409 'stale_version' with the
  current version. Only fields in the endpoint's allow-list may change.

B-DB. Database additions (migration 025)
  hr.user_shortcuts: user_id NOT NULL -> hr.app_users, menu_item_id NOT NULL ->
  hr.menu_items, label_override TEXT NULL, sort_order SMALLINT NOT NULL DEFAULT 100,
  UNIQUE (user_id, menu_item_id); RLS: own rows only; a shortcut is allowed only for a
  menu item the user can see (hr.user_menu).
  hr.field_help: screen_code TEXT NOT NULL, field_name TEXT NOT NULL, help_en TEXT NOT NULL,
  help_bn TEXT NULL, UNIQUE (screen_code, field_name); readable by all signed-in roles;
  writes need masters 'edit'.
  ALTER hr.field_rules ADD is_required BOOLEAN NOT NULL DEFAULT false
  (CHECK: is_required only with access 'edit').
  ALTER hr.system_parameters ADD office_id uuid NULL -> hr.offices; replace the unique
  key with UNIQUE NULLS NOT DISTINCT (param_key, office_id, effective_from).
  hr.param_for_office(p_key TEXT, p_office_id uuid, p_as_of DATE DEFAULT current_date)
  RETURNS TEXT - the value for the nearest office in hr.office_ancestors(p_office_id)
  that has a row valid on p_as_of, else the global (office_id NULL) value; error naming
  the key when none. hr.param stays global and unchanged.
  Views (security_invoker): hr.v_audit_log (audit rows with username and display name,
  table, row id, action, changed columns, time in Asia/Dhaka); hr.v_users_with_roles
  (users with current roles and scopes as text); hr.v_role_permission_grid (every role x
  resource with the five flags, false when no row).
  SQL tests:
  t215_shortcuts     a user can add a shortcut to a visible menu item, not to one they
                     cannot see, and cannot read another user's shortcuts.
  t216_field_rules   is_required with access 'read' fails; with 'edit' works.
  t217_office_param  a zone override applies to its branches, not to another zone; the
                     global value applies elsewhere; hr.param still returns the global one.
  t218_views         v_role_permission_grid has roles x resources rows; v_audit_log shows
                     the username for an audited change.

C. Roles, permissions, field rules (admin_roles.py; users_roles resource)
  GET /admin/roles (list pattern), POST /admin/roles, PATCH /admin/roles/{id} (system
  roles: only name and description), GET /admin/roles/{id}/permissions (grid),
  PUT /admin/roles/{id}/permissions (full grid replace for that role, in one
  transaction; resources not sent keep their rows), GET/POST/PATCH
  /admin/roles/{id}/field-rules.

D. Menus, shortcuts, field help (admin_menus.py)
  GET /admin/menus (tree), POST, PATCH (masters 'edit' - admin menu builder);
  GET /me/shortcuts, PUT /me/shortcuts (the user's own list; any signed-in user);
  GET /field-help?screen=... (any signed-in user), PUT /admin/field-help (masters 'edit').

E. Settings (admin_params.py; system_parameters resource)
  GET /admin/parameters (current value per key, global and per office, with category
  so functional / financial / security / system are listed separately), GET
  /admin/parameters/{key}/history, POST /admin/parameters/{key}/values {value,
  effective_from, office_id?} - validated against value_type; is_editable false ->
  403; goes through F when an approval rule applies.

F. Maker-checker (approvals.py, routers/approvals.py)
  Every create / edit / deactivate in this step first checks hr.approval_rules for its
  resource and action (and amount where relevant). When a rule applies, the API stores
  an hr.approval_requests row with payload {handler, args} and returns 202
  {approval_request_id, status 'pending'} instead of applying.
  A handler registry maps handler names to service functions (e.g.
  'offices.create', 'parameters.add_value', 'roles.set_permissions', 'users.assign_role').
  GET /approvals/inbox (requests the user can decide - list pattern), GET
  /approvals/mine, POST /approvals/{id}/approve - runs the handler inside the same
  transaction as the decision, as the checker; if the handler raises, everything rolls
  back and the response carries the error (request stays pending); POST
  /approvals/{id}/reject {note}, POST /approvals/{id}/cancel (maker only).
  GET/POST/PATCH /admin/approval-rules (users_roles 'edit').
  Seed (provisional): system_parameters edit -> super_admin; users_roles create, edit ->
  super_admin; organisation create, edit, deactivate -> hrd_officer.

G. Organisation, geography and masters (admin_org.py, admin_masters.py)
  Offices: GET list (pattern; fields code, name, level, parent, district, active),
  GET /admin/offices/tree, GET /{id} (with path and active child count), POST, PATCH,
  POST /{id}/close {closed_on}. Departments: list, POST, PATCH.
  POST /admin/offices/import (CSV columns: office_code, name_en, name_bn, office_level,
  parent_code, district_code, address_line, phone, email, opened_on; parents may appear
  later in the file - process in dependency order) and POST /admin/geo/thanas/import
  (district_code, name_en, name_bn, code): ?commit=false returns every row with 'ok' or
  the error; ?commit=true applies all in one transaction, or nothing if any row fails.
  (importing.py: UTF-8 with or without BOM, max 5,000 rows, header check.)
  Geography: GET divisions, districts (?division), thanas (?district).
  Masters (generic, one service, one router with a table allow-list): designations,
  posts, employee_classes, employment_statuses, quota_types, religions, leave_types,
  exam_levels, education_boards - GET list, GET one, POST, PATCH (codes cannot change),
  POST /{id}/deactivate. Each master declares its editable fields.
  Pay scales: GET /admin/pay-scales, GET /{id}/grades (with steps from
  hr.v_pay_grade_steps), POST /admin/pay-scales (with grades) and POST
  /admin/pay-grades/{id}/generate-steps (masters 'edit').

H. Users (admin_users.py; users_roles resource)
  GET /admin/users (pattern over hr.v_users_with_roles), GET /{id}, POST {username,
  display_name, email, home_office_id, employee_id?} - creates the user with a
  temporary password (policy-compliant, returned once, must_change_password true),
  PATCH (display_name, email, home_office_id, employee_id, status 'disabled' or
  'active' - disabling ends the user's sessions), GET /{id}/roles, POST /{id}/roles
  {role_id, scope_kind, scope_office_id, valid_from, valid_to}, PATCH
  /admin/user-roles/{id} {valid_to} (ending an assignment). Reset and unlock stay in
  step 31.

I. Audit (audit.py; audit_trail resource)
  GET /audit/log (pattern over hr.v_audit_log; filters user, table_name, row_id,
  action, occurred_at between), GET /audit/login-attempts, GET
  /audit/sensitive-reveals. Read-only.

J. Backend tests
  test_b21_list_pattern   paging, sorting, keyword with wildcard, eq / between / in /
                          is_null filters work; an unknown field or op gives 422.
  test_b22_injection      filter and keyword values like "x'; drop table --" are
                          harmless and hr.offices still exists.
  test_b23_stale_version  two PATCHes with the same version: the second gets 409.
  test_b24_offices        create, update, close; closing with open branches gives the
                          database rule message (422).
  test_b25_office_import  a CSV with a child before its parent imports in dry run with
                          all 'ok'; a bad parent code fails that row; commit applies all
                          or nothing.
  test_b26_masters        create and deactivate a designation; changing its code is
                          refused; a branch_manager cannot create one (403).
  test_b27_roles_grid     PUT permissions replaces the grid; the checks in step 31
                          (require) follow it immediately.
  test_b28_field_rules    a hidden field rule makes hr.field_access return 'hidden' for
                          that role; is_required with 'read' is refused.
  test_b29_users          create returns a temporary password once; disabling ends the
                          user's sessions; a zone admin cannot create a user in another
                          zone.
  test_b30_approval_flow  with the parameters rule, a new value returns 202 pending; the
                          maker cannot approve; super_admin approves and the value now
                          exists; rejecting leaves nothing changed.
  test_b31_approval_fail  an approval whose handler hits a database rule rolls back and
                          the request stays pending with the error.
  test_b32_office_params  a zone override is used by hr.param_for_office for a branch
                          in that zone and not for another zone.
  test_b33_shortcuts_help a user saves shortcuts to visible items only; field help is
                          returned for a screen.
  test_b34_audit_view     a change made through the API appears in /audit/log with the
                          username; a user without audit_trail view gets 403.

Functional rules
- Every list endpoint uses the shared list pattern; every update uses the version check.
- Entries covered by an approval rule are never applied without a different user's approval.
- Imports are all-or-nothing and always offer a dry run first.
- No admin API lets a user grant access wider than their own (database rules from step 04
  enforce this; the API passes the error through).

Non-functional rules
- List endpoints return a 25-row page in under 300 ms with 5,000 rows behind them.
- Office import of 600 rows (dry run) in under 5 s.

Acceptance criteria
- db/tools/run_tests.ps1 passes t01 to t218.
- backend/tools/test.ps1 passes b01 to b34; ruff check passes.

Assumptions
- Steps 30 and 31 are done.
- RAKUB supplies the real office and thana CSV files later; they load through these imports.
