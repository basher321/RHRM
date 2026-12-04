-- 031_ops.sql  (specs/42_ops_jobs_backup_sso_deploy.md, Contract A seed)
-- The scheduler's service account (no password; it never signs in - the job runner sets
-- app.user_id to it), its role with the permissions the jobs need, and the job parameters.
-- Safe to run twice.

BEGIN;

INSERT INTO hr.roles (role_code, name_en, is_system)
VALUES ('scheduler_jobs', 'Scheduled jobs (service)', true)
ON CONFLICT (role_code) DO NOTHING;

INSERT INTO hr.role_permissions
  (role_id, resource_id, can_view, can_create, can_edit, can_approve, can_export)
SELECT r.id, res.id, true, p.c, p.e, false, false
  FROM (VALUES
    ('service_events',   true,  true),
    ('employee_records', false, true),
    ('attendance',       true,  true),
    ('leave',            true,  true),
    ('loans',            true,  true),
    ('welfare_fund',     true,  true),
    ('superannuation',   false, true),
    ('audit_trail',      false, true)
  ) AS p (code, c, e)
  JOIN hr.resources res ON res.resource_code = p.code
  CROSS JOIN hr.roles r
 WHERE r.role_code = 'scheduler_jobs'
ON CONFLICT DO NOTHING;

INSERT INTO hr.app_users (username, display_name, status, is_system, must_change_password)
VALUES ('svc_scheduler', 'Scheduled jobs', 'disabled', true, false)
ON CONFLICT (username) DO NOTHING;

INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id, valid_from)
SELECT u.id, r.id, 'all_offices', NULL, '2000-01-01'
  FROM hr.app_users u CROSS JOIN hr.roles r
 WHERE u.username = 'svc_scheduler' AND r.role_code = 'scheduler_jobs'
   AND NOT EXISTS (SELECT 1 FROM hr.user_roles ur WHERE ur.user_id = u.id AND ur.role_id = r.id);

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('archive_after_years',         'system', 'integer', '3',     '2000-01-01',
   'Log rows (audit, punches, login attempts, report runs) older than this move to the archive schema'),
  ('job_enabled_refresh_current', 'system', 'boolean', 'true',  '2000-01-01', 'Nightly job: refresh current employee data'),
  ('job_enabled_prl_retirement',  'system', 'boolean', 'true',  '2000-01-01', 'Nightly job: PRL and retirement status'),
  ('job_enabled_attendance',      'system', 'boolean', 'true',  '2000-01-01', 'Nightly job: process yesterday''s attendance'),
  ('job_enabled_leave_accrual',   'system', 'boolean', 'true',  '2000-01-01', 'Monthly job: leave accrual'),
  ('job_enabled_casual_year',     'system', 'boolean', 'true',  '2000-01-01', 'Yearly job: casual leave for the new year'),
  ('job_enabled_welfare_monthly', 'system', 'boolean', 'true',  '2000-01-01', 'Monthly job: welfare fund contributions'),
  ('job_enabled_loan_interest',   'system', 'boolean', 'false', '2000-01-01', 'Monthly job: loan interest (CONFIRM WITH RAKUB)'),
  ('job_enabled_archive',         'system', 'boolean', 'true',  '2000-01-01', 'Monthly job: archive old log rows'),
  ('job_enabled_cleanup',         'system', 'boolean', 'true',  '2000-01-01', 'Nightly job: expired report files and stale sessions'),
  ('job_enabled_health',          'system', 'boolean', 'true',  '2000-01-01', 'Nightly job: database health check')
ON CONFLICT DO NOTHING;

COMMIT;
