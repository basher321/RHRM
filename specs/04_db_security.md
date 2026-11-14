# 04 - Security: users, roles, permissions, data access, approvals

Purpose
Control who can sign in, what each user may do, and which offices' data each user
may see. Provide maker-checker approval, login lockout, password rules, sessions and
menus, as the HRMS specification requires (configurable RBAC, module/screen/field/user
level security, parameterised approval, auto logout, full audit trail).

Scope
Exactly these files:
1. db/migrations/004_security.sql - everything in Contract.
2. db/seed/004_security.sql - resources, roles, role permissions, menu items, new
   parameters and the disabled superadmin user. Safe to run twice.
3. db/tests/t25..t34 - one file per acceptance criterion.
No employee table yet. hr.app_users.employee_id has no foreign key in this step;
step 05 adds it.

Contract
All tables: uuid id PK (except hr.login_attempts), created_at, updated_at where rows
change, standard triggers attached, default privileges from step 01 unless stated.

Audit masking (CREATE OR REPLACE audit.log_change): in old_data and new_data, replace
the value of every key ending in '_hash' or '_enc' with the text '***'. Everything
else in the function is unchanged.

hr.app_users
  username TEXT NOT NULL UNIQUE CHECK (username = lower(username) AND username ~ '^[a-z0-9._-]{3,40}$'),
  display_name TEXT NOT NULL, email TEXT NULL,
  employee_id uuid NULL                       -- FK added in step 05
  home_office_id uuid NULL -> hr.offices,
  password_hash TEXT NULL CHECK (password_hash IS NULL OR password_hash LIKE '$argon2id$%'),
  password_changed_at timestamptz NULL, must_change_password BOOLEAN NOT NULL DEFAULT true,
  failed_login_count SMALLINT NOT NULL DEFAULT 0, locked_until timestamptz NULL,
  last_login_at timestamptz NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','locked','disabled')),
  is_system BOOLEAN NOT NULL DEFAULT false.
  CHECK (status = 'disabled' OR password_hash IS NOT NULL).

hr.user_password_history
  user_id uuid NOT NULL -> hr.app_users, password_hash TEXT NOT NULL, created_at.
  A trigger on hr.app_users copies the old hash here whenever password_hash changes.
  rakub_app: SELECT, INSERT only.

hr.roles
  role_code TEXT NOT NULL UNIQUE, name_en TEXT NOT NULL, name_bn TEXT NULL,
  description TEXT NULL, is_system BOOLEAN NOT NULL DEFAULT false,
  is_active BOOLEAN NOT NULL DEFAULT true.
  A system role can never be deactivated or have its role_code changed (trigger).

hr.resources                                  -- the areas permissions apply to
  resource_code TEXT NOT NULL UNIQUE, name_en TEXT NOT NULL, module_code TEXT NULL
  (e.g. 'M01'), is_active BOOLEAN NOT NULL DEFAULT true.

hr.role_permissions
  role_id -> hr.roles, resource_id -> hr.resources,
  can_view, can_create, can_edit, can_approve, can_export BOOLEAN NOT NULL DEFAULT false,
  UNIQUE (role_id, resource_id).
  CHECK: create, edit, approve or export each require can_view.

hr.field_rules
  role_id -> hr.roles, resource_id -> hr.resources, field_name TEXT NOT NULL,
  access TEXT NOT NULL CHECK (access IN ('hidden','read','edit')),
  UNIQUE (role_id, resource_id, field_name).

hr.user_roles
  user_id -> hr.app_users, role_id -> hr.roles,
  scope_kind TEXT NOT NULL CHECK (scope_kind IN ('all_offices','office_tree','own_office','own_record')),
  scope_office_id uuid NULL -> hr.offices,
  valid_from DATE NOT NULL DEFAULT current_date, valid_to DATE NULL,
  CHECK ((scope_kind = 'all_offices') = (scope_office_id IS NULL) OR scope_kind = 'own_record'),
  CHECK (valid_to IS NULL OR valid_to >= valid_from),
  UNIQUE (user_id, role_id, scope_kind, scope_office_id).
  The last current assignment of the role 'super_admin' to an active or system user
  can never be ended (trigger; error names super_admin).

hr.menu_items
  menu_code TEXT NOT NULL UNIQUE, parent_id uuid NULL -> hr.menu_items,
  label_en TEXT NOT NULL, label_bn TEXT NULL, route TEXT NULL,
  resource_id uuid NULL -> hr.resources, sort_order SMALLINT NOT NULL DEFAULT 100,
  is_active BOOLEAN NOT NULL DEFAULT true.

hr.user_sessions
  user_id -> hr.app_users, token_hash TEXT NOT NULL UNIQUE,
  started_at timestamptz NOT NULL DEFAULT now(), last_seen_at timestamptz NOT NULL DEFAULT now(),
  ended_at timestamptz NULL,
  end_reason TEXT NULL CHECK (end_reason IN ('logout','timeout','forced','expired')),
  client_ip TEXT NULL, user_agent TEXT NULL,
  CHECK ((ended_at IS NULL) = (end_reason IS NULL)).

hr.login_attempts
  id BIGINT GENERATED ALWAYS AS IDENTITY PK, username_tried TEXT NOT NULL,
  user_id uuid NULL, attempted_at timestamptz NOT NULL DEFAULT now(),
  success BOOLEAN NOT NULL, reason TEXT NULL, client_ip TEXT NULL.
  rakub_app: SELECT only (written by hr.record_login). No audit trigger.

hr.approval_rules
  resource_id -> hr.resources,
  action TEXT NOT NULL CHECK (action IN ('create','edit','deactivate')),
  requires_approval BOOLEAN NOT NULL DEFAULT true,
  max_amount_poisha BIGINT NULL CHECK (max_amount_poisha >= 0)  -- limit for this rule
  approver_role_id uuid NOT NULL -> hr.roles,
  UNIQUE (resource_id, action, approver_role_id).

hr.approval_requests
  resource_id -> hr.resources, action TEXT NOT NULL (same list),
  record_id uuid NULL, payload jsonb NOT NULL,
  amount_poisha BIGINT NULL CHECK (amount_poisha >= 0),
  office_id uuid NULL -> hr.offices          -- office the record belongs to
  maker_user_id uuid NOT NULL -> hr.app_users,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected','cancelled')),
  checker_user_id uuid NULL -> hr.app_users, decided_at timestamptz NULL, decision_note TEXT NULL,
  CHECK (checker_user_id IS NULL OR checker_user_id <> maker_user_id),
  CHECK ((status = 'pending') = (decided_at IS NULL)).
  Trigger: a decision (approved/rejected) requires checker_user_id = hr.current_user_id(),
  that user must have can_approve on the resource, the office must be in the checker's
  scope, and, when amount_poisha is set, an approval rule for one of the checker's
  roles must allow it (max_amount_poisha NULL = no limit). Only the maker may cancel.
  A decided request can never change again.

Functions (SET search_path = hr, pg_temp; STABLE unless they write):
- hr.user_scope_offices(p_user_id uuid DEFAULT hr.current_user_id()) RETURNS SETOF uuid
  Offices the user may see today from current assignments: all_offices -> every
  office; office_tree -> hr.office_descendants(scope_office_id); own_office -> that
  office; own_record -> none (handled per table in later steps).
- hr.has_all_offices(p_user_id uuid DEFAULT hr.current_user_id()) RETURNS BOOLEAN.
- hr.can_see_office(p_office_id uuid) RETURNS BOOLEAN - true if the office is in scope,
  or if p_office_id IS NULL and the user has all_offices.
- hr.has_permission(p_resource_code TEXT, p_action TEXT, p_user_id uuid DEFAULT
  hr.current_user_id()) RETURNS BOOLEAN - any current, active role grants it.
  p_action is one of view, create, edit, approve, export; anything else raises an error.
- hr.field_access(p_resource_code TEXT, p_field TEXT, p_user_id uuid DEFAULT
  hr.current_user_id()) RETURNS TEXT - the most open access over the user's roles;
  'edit' if no rule exists and the user can edit, 'read' if they can only view,
  'hidden' if they cannot view.
- hr.user_menu(p_user_id uuid DEFAULT hr.current_user_id()) RETURNS TABLE(menu_code,
  parent_code, label_en, label_bn, route, sort_order) - active items whose resource
  the user can view (items with no resource are always shown), and parents of shown items.
- hr.get_login_user(p_username TEXT) RETURNS TABLE(user_id, password_hash, status,
  locked_until, must_change_password, password_expired BOOLEAN) - SECURITY DEFINER,
  for the backend's sign-in check. password_expired uses parameter password_expiry_days.
- hr.record_login(p_username TEXT, p_success BOOLEAN, p_client_ip TEXT, p_reason TEXT)
  RETURNS TEXT - SECURITY DEFINER. Writes hr.login_attempts. On failure adds 1 to
  failed_login_count; when it reaches max_failed_logins, sets status 'locked' and
  locked_until = now() + lockout_minutes. On success resets the count, clears an
  expired lock (status back to 'active'), sets last_login_at. Returns the resulting
  status. An unknown username is recorded with user_id NULL and returns 'unknown'.
- hr.password_reused(p_user_id uuid, p_new_hash TEXT) is NOT provided: argon2 hashes
  are salted, so the backend checks reuse by verifying the new password against the
  hashes returned by hr.recent_password_hashes(p_user_id uuid) (SECURITY DEFINER;
  last password_history_count hashes).
All functions: EXECUTE to rakub_app; rakub_report gets the STABLE ones.

Row-level security (ENABLE and FORCE):
- hr.app_users: SELECT when id = current user, or (has_permission('users_roles','view')
  and can_see_office(home_office_id)). INSERT/UPDATE need 'create'/'edit' on
  users_roles and can_see_office(home_office_id).
- hr.user_roles: SELECT own rows, or users_roles view with the assigned user visible.
  INSERT/UPDATE need users_roles edit; scope_office_id must be in the granter's scope
  unless the granter has all_offices (no one can grant wider than they hold).
- hr.approval_requests: SELECT if maker, or can_approve on the resource and
  can_see_office(office_id). INSERT only with maker_user_id = current user.
- hr.user_sessions: SELECT/UPDATE own rows only; INSERT with user_id = current user.
Tables without RLS in this step: roles, resources, role_permissions, field_rules,
menu_items (readable by all signed-in users; writes need the matching permission,
enforced by the backend).

Seed (db/seed/004_security.sql)
Parameters (hr.system_parameters, effective 2000-01-01, category security):
  password_history_count=5, lockout_minutes=30, session_absolute_hours=12.
Resources (resource_code, module): organisation, masters, users_roles,
  system_parameters, audit_trail, employee_records (M01), service_events (M02/M03),
  transfers (M04), promotions (M05/M06), acr (M07), nominees (M08), pay_fixation (M09),
  attendance (M10), training (M11), medical_claims (M12), rewards (M13), leave (M14),
  audit_observations (M15), provident_fund (M16-M18), superannuation (M19),
  welfare_fund (M20), loans (M21), salary_allowances (M22), income_tax (M23),
  disciplinary_cases (M24), payroll_runs (M25), reports (M26), adhoc_reports (M26).
Roles (is_system for super_admin only): super_admin, hrd_officer, payroll_officer,
  zonal_hr, branch_manager, employee_self_service, auditor_readonly.
Permissions (starting point):
  super_admin: everything on every resource.
  hrd_officer: view/create/edit/export on all people, service, leave, training, ACR,
    nominees, discipline resources; approve on leave, transfers, promotions; view only
    on payroll_runs, system_parameters, audit_trail.
  payroll_officer: full on payroll_runs, salary_allowances, income_tax, provident_fund,
    loans, superannuation, welfare_fund except approve on payroll_runs; view on
    employee_records, pay_fixation, attendance, leave; view/export on reports.
  zonal_hr: view on employee_records, service_events; view/create/edit/approve on
    leave and attendance; view/export on reports.
  branch_manager: view on employee_records; view/create/approve on leave; view/create
    on attendance; view on reports.
  employee_self_service: view on employee_records, provident_fund, attendance,
    nominees; view/create on leave and acr (own record only, applied in later steps).
  auditor_readonly: view and export on every resource; nothing else.
Field rules: employee_self_service -> employee_records.nid_enc = hidden;
  branch_manager -> employee_records.nid_enc = hidden.
Menu items: one per screen of the design reference (dashboard, modules, employees,
  employee_profile, attendance, leave, payroll, provident_fund, reports,
  administration), each linked to its resource; dashboard and modules have none.
User: superadmin (display 'System Administrator', is_system, status 'disabled',
  no password, must_change_password) with super_admin, scope all_offices.

Functional rules
- No one can grant a scope wider than their own, or a role they do not hold, unless
  they are super_admin.
- Maker and checker are always different people.
- Password and session token values never enter audit.log in readable form.
- Locked users unlock only by time (locked_until passed and a successful login) or by
  an admin setting status 'active'.
- Business rows are never deleted; access ends by setting valid_to or status.

Edge cases
- has_permission with action 'delete' -> error.
- An assignment with valid_to yesterday gives no access today.
- A user with two roles gets the most open permission of the two.
- own_office scope on a zone does not include the zone's branches.
- Approving one's own request -> rejected by CHECK.
- A request for 7,00,000 taka against a rule with a 5,00,000 taka limit -> rejected.
- A 6th failed login for a locked user keeps it locked and records the attempt.

Non-functional rules
- hr.user_scope_offices and hr.has_permission are fast enough to run inside RLS
  policies: under 5 ms each with 600 offices and 500 users.
- RLS is enabled AND forced on every table that has policies.

Acceptance criteria (run as rakub_app; set app.user_id to the superadmin id to build
test users and roles; everything inside BEGIN ... ROLLBACK; do not depend on sample data)
t25_user_rules     A non-argon2id hash is rejected; an active user without a hash is
                   rejected; changing a hash writes the old one to password history.
t26_lockout        5 failed record_login calls lock the user with locked_until about
                   30 minutes ahead; a 6th failure keeps it locked; an unknown
                   username returns 'unknown'.
t27_permissions    has_permission follows role_permissions; two roles combine to the
                   most open; an ended assignment grants nothing; 'delete' raises.
t28_scope          office_tree on a zone covers the zone and its branches;
                   own_office covers only the zone; all_offices covers every office.
t29_rls_users      A branch-scoped admin sees itself and users of its branch but not
                   users of another zone; cannot insert a user into another zone.
t30_maker_checker  A maker cannot approve their own request; a checker without
                   approve permission is rejected; an over-limit amount is rejected;
                   a valid approval sets decided_at; a decided request cannot change.
t31_sessions       A session with ended_at but no end_reason is rejected; a user
                   cannot read another user's sessions.
t32_menu           user_menu for employee_self_service shows employees and leave but
                   not payroll or administration; dashboard always shows.
t33_system_guard   Deactivating super_admin fails; ending the last super_admin
                   assignment fails; a granter cannot assign a wider scope than theirs.
t34_audit_mask     After a password_hash change, the audit.log row shows '***' for
                   password_hash in both old_data and new_data.
Each test prints 'OK tNN_name' when it passes and raises an error naming the test
when it fails.

Assumptions
- Steps 01-03 are applied and tests t01-t24 pass.
- The backend (later step) hashes passwords with argon2id, generates session tokens,
  stores only their SHA-256 hash, sets app.user_id on every request, and enforces
  session timeout using session_timeout_minutes and session_absolute_hours.
- Applying an approved change to its target record is backend work in later steps;
  this step stores and guards the request and decision.
