-- 028_attendance_gateway.sql  (specs/36_api_attendance_leave.md, Contract A)
-- The service account used by device pushes (/api/v1/devices/punches) and its role.
-- The account has no password and is disabled, so nobody can sign in with it; device
-- requests only act as it inside their own transaction. Safe to run more than once.
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed).

BEGIN;

INSERT INTO hr.app_users (username, display_name, password_hash, must_change_password, status, is_system)
VALUES ('svc_attendance', 'Attendance device gateway', NULL, false, 'disabled', true)
ON CONFLICT (username) DO NOTHING;

INSERT INTO hr.roles (role_code, name_en, is_system)
VALUES ('attendance_gateway', 'Attendance device gateway', true)
ON CONFLICT (role_code) DO NOTHING;

INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit, can_approve, can_export)
SELECT r.id, res.id, true, true, false, false, false
  FROM hr.roles r, hr.resources res
 WHERE r.role_code = 'attendance_gateway' AND res.resource_code = 'attendance'
ON CONFLICT (role_id, resource_id) DO NOTHING;

INSERT INTO hr.user_roles (user_id, role_id, scope_kind)
SELECT u.id, r.id, 'all_offices'
  FROM hr.app_users u, hr.roles r
 WHERE u.username = 'svc_attendance' AND r.role_code = 'attendance_gateway'
   AND NOT EXISTS (SELECT 1 FROM hr.user_roles ur WHERE ur.user_id = u.id AND ur.role_id = r.id);

COMMIT;
