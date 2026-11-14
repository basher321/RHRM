-- 004_security.sql
-- Starter rows for specs/04 Security (migration 005_security): parameters, resources,
-- roles, role permissions, field rules, menu items and the disabled superadmin user.
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
--
-- Role permissions are a starting point (CONFIRM WITH RAKUB). Groups used for
-- hrd_officer: people = employee_records; service = service_events, transfers,
-- promotions, pay_fixation; discipline = disciplinary_cases. "Full" = view, create,
-- edit, approve and export.

BEGIN;

-- Parameters --------------------------------------------------------------------------

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('password_history_count', 'security', 'integer', '5',  '2000-01-01',
   'Number of previous passwords a user may not reuse'),
  ('lockout_minutes',        'security', 'integer', '30', '2000-01-01',
   'Minutes a user stays locked after too many failed logins'),
  ('session_absolute_hours', 'security', 'integer', '12', '2000-01-01',
   'Hours after which a session ends even if it is in use')
ON CONFLICT DO NOTHING;

-- Resources ---------------------------------------------------------------------------

INSERT INTO hr.resources (resource_code, name_en, module_code)
VALUES
  ('organisation',       'Organisation',             NULL),
  ('masters',            'Master lists',             NULL),
  ('users_roles',        'Users and roles',          NULL),
  ('system_parameters',  'System parameters',        NULL),
  ('audit_trail',        'Audit trail',              NULL),
  ('employee_records',   'Employee records',         'M01'),
  ('service_events',     'Service events',           'M02/M03'),
  ('transfers',          'Transfers',                'M04'),
  ('promotions',         'Promotions',               'M05/M06'),
  ('acr',                'Annual confidential reports', 'M07'),
  ('nominees',           'Nominees',                 'M08'),
  ('pay_fixation',       'Pay fixation',             'M09'),
  ('attendance',         'Attendance',               'M10'),
  ('training',           'Training',                 'M11'),
  ('medical_claims',     'Medical claims',           'M12'),
  ('rewards',            'Rewards',                  'M13'),
  ('leave',              'Leave',                    'M14'),
  ('audit_observations', 'Audit observations',       'M15'),
  ('provident_fund',     'Provident fund',           'M16-M18'),
  ('superannuation',     'Superannuation',           'M19'),
  ('welfare_fund',       'Welfare fund',             'M20'),
  ('loans',              'Loans',                    'M21'),
  ('salary_allowances',  'Salary and allowances',    'M22'),
  ('income_tax',         'Income tax',               'M23'),
  ('disciplinary_cases', 'Disciplinary cases',       'M24'),
  ('payroll_runs',       'Payroll runs',             'M25'),
  ('reports',            'Reports',                  'M26'),
  ('adhoc_reports',      'Ad hoc reports',           'M26')
ON CONFLICT (resource_code) DO NOTHING;

-- Roles -------------------------------------------------------------------------------

INSERT INTO hr.roles (role_code, name_en, is_system)
VALUES
  ('super_admin',           'Super Administrator',   true),
  ('hrd_officer',           'HRD Officer',           false),
  ('payroll_officer',       'Payroll Officer',       false),
  ('zonal_hr',              'Zonal HR',              false),
  ('branch_manager',        'Branch Manager',        false),
  ('employee_self_service', 'Employee Self Service', false),
  ('auditor_readonly',      'Auditor (read only)',   false)
ON CONFLICT (role_code) DO NOTHING;

-- Role permissions --------------------------------------------------------------------

-- super_admin: everything on every resource.
INSERT INTO hr.role_permissions
  (role_id, resource_id, can_view, can_create, can_edit, can_approve, can_export)
SELECT r.id, res.id, true, true, true, true, true
  FROM hr.roles r CROSS JOIN hr.resources res
 WHERE r.role_code = 'super_admin'
ON CONFLICT (role_id, resource_id) DO NOTHING;

-- auditor_readonly: view and export on every resource.
INSERT INTO hr.role_permissions
  (role_id, resource_id, can_view, can_create, can_edit, can_approve, can_export)
SELECT r.id, res.id, true, false, false, false, true
  FROM hr.roles r CROSS JOIN hr.resources res
 WHERE r.role_code = 'auditor_readonly'
ON CONFLICT (role_id, resource_id) DO NOTHING;

-- Other roles: (view, create, edit, approve, export).
INSERT INTO hr.role_permissions
  (role_id, resource_id, can_view, can_create, can_edit, can_approve, can_export)
SELECT r.id, res.id, p.v, p.c, p.e, p.a, p.x
  FROM (VALUES
    ('hrd_officer',           'employee_records',   true,  true,  true,  false, true),
    ('hrd_officer',           'service_events',     true,  true,  true,  false, true),
    ('hrd_officer',           'transfers',          true,  true,  true,  true,  true),
    ('hrd_officer',           'promotions',         true,  true,  true,  true,  true),
    ('hrd_officer',           'pay_fixation',       true,  true,  true,  false, true),
    ('hrd_officer',           'leave',              true,  true,  true,  true,  true),
    ('hrd_officer',           'training',           true,  true,  true,  false, true),
    ('hrd_officer',           'acr',                true,  true,  true,  false, true),
    ('hrd_officer',           'nominees',           true,  true,  true,  false, true),
    ('hrd_officer',           'disciplinary_cases', true,  true,  true,  false, true),
    ('hrd_officer',           'payroll_runs',       true,  false, false, false, false),
    ('hrd_officer',           'system_parameters',  true,  false, false, false, false),
    ('hrd_officer',           'audit_trail',        true,  false, false, false, false),

    ('payroll_officer',       'payroll_runs',       true,  true,  true,  false, true),
    ('payroll_officer',       'salary_allowances',  true,  true,  true,  true,  true),
    ('payroll_officer',       'income_tax',         true,  true,  true,  true,  true),
    ('payroll_officer',       'provident_fund',     true,  true,  true,  true,  true),
    ('payroll_officer',       'loans',              true,  true,  true,  true,  true),
    ('payroll_officer',       'superannuation',     true,  true,  true,  true,  true),
    ('payroll_officer',       'welfare_fund',       true,  true,  true,  true,  true),
    ('payroll_officer',       'employee_records',   true,  false, false, false, false),
    ('payroll_officer',       'pay_fixation',       true,  false, false, false, false),
    ('payroll_officer',       'attendance',         true,  false, false, false, false),
    ('payroll_officer',       'leave',              true,  false, false, false, false),
    ('payroll_officer',       'reports',            true,  false, false, false, true),

    ('zonal_hr',              'employee_records',   true,  false, false, false, false),
    ('zonal_hr',              'service_events',     true,  false, false, false, false),
    ('zonal_hr',              'leave',              true,  true,  true,  true,  false),
    ('zonal_hr',              'attendance',         true,  true,  true,  true,  false),
    ('zonal_hr',              'reports',            true,  false, false, false, true),

    ('branch_manager',        'employee_records',   true,  false, false, false, false),
    ('branch_manager',        'leave',              true,  true,  false, true,  false),
    ('branch_manager',        'attendance',         true,  true,  false, false, false),
    ('branch_manager',        'reports',            true,  false, false, false, false),

    ('employee_self_service', 'employee_records',   true,  false, false, false, false),
    ('employee_self_service', 'provident_fund',     true,  false, false, false, false),
    ('employee_self_service', 'attendance',         true,  false, false, false, false),
    ('employee_self_service', 'nominees',           true,  false, false, false, false),
    ('employee_self_service', 'leave',              true,  true,  false, false, false),
    ('employee_self_service', 'acr',                true,  true,  false, false, false)
  ) AS p (role_code, resource_code, v, c, e, a, x)
  JOIN hr.roles r       ON r.role_code = p.role_code
  JOIN hr.resources res ON res.resource_code = p.resource_code
ON CONFLICT (role_id, resource_id) DO NOTHING;

-- Field rules -------------------------------------------------------------------------

INSERT INTO hr.field_rules (role_id, resource_id, field_name, access)
SELECT r.id, res.id, 'nid_enc', 'hidden'
  FROM hr.roles r CROSS JOIN hr.resources res
 WHERE r.role_code IN ('employee_self_service', 'branch_manager')
   AND res.resource_code = 'employee_records'
ON CONFLICT (role_id, resource_id, field_name) DO NOTHING;

-- Menu items (one per screen of the design reference) ---------------------------------

INSERT INTO hr.menu_items (menu_code, label_en, resource_id)
SELECT m.menu_code, m.label_en, res.id
  FROM (VALUES
    ('dashboard',        'Dashboard',        NULL),
    ('modules',          'Modules',          NULL),
    ('employees',        'Employees',        'employee_records'),
    ('employee_profile', 'Employee Profile', 'employee_records'),
    ('attendance',       'Attendance',       'attendance'),
    ('leave',            'Leave',            'leave'),
    ('payroll',          'Payroll',          'payroll_runs'),
    ('provident_fund',   'Provident Fund',   'provident_fund'),
    ('reports',          'Reports',          'reports'),
    ('administration',   'Administration',   'users_roles')
  ) AS m (menu_code, label_en, resource_code)
  LEFT JOIN hr.resources res ON res.resource_code = m.resource_code
ON CONFLICT (menu_code) DO NOTHING;

-- Superadmin (disabled, no password) --------------------------------------------------

INSERT INTO hr.app_users (username, display_name, status, is_system, must_change_password)
VALUES ('superadmin', 'System Administrator', 'disabled', true, true)
ON CONFLICT (username) DO NOTHING;

INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id, valid_from)
SELECT u.id, r.id, 'all_offices', NULL, '2000-01-01'
  FROM hr.app_users u CROSS JOIN hr.roles r
 WHERE u.username = 'superadmin'
   AND r.role_code = 'super_admin'
   AND NOT EXISTS (SELECT 1 FROM hr.user_roles ur
                    WHERE ur.user_id = u.id AND ur.role_id = r.id
                      AND ur.scope_kind = 'all_offices');

COMMIT;
