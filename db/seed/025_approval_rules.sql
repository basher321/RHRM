-- 025_approval_rules.sql
-- Default maker-checker rules for specs/32 F. PROVISIONAL - CONFIRM WITH RAKUB.
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
--
-- - system_parameters edit -> super_admin (on).
-- - users_roles create, edit -> super_admin, seeded with requires_approval = false:
--   with a single super_admin no one could approve that user's requests (maker and
--   checker must differ). Create a second super_admin first, then switch these rules
--   on with PATCH /api/v1/admin/approval-rules/{id}.
-- - organisation create, edit, deactivate -> hrd_officer (on). The approval guard
--   needs the checker to hold 'approve' on the resource, so hrd_officer also gets
--   view + approve on organisation (only if it has no organisation row yet).

BEGIN;

INSERT INTO hr.approval_rules (resource_id, action, requires_approval, approver_role_id)
SELECT res.id, x.action, x.requires_approval, r.id
  FROM (VALUES
    ('system_parameters', 'edit',       true,  'super_admin'),
    ('users_roles',       'create',     false, 'super_admin'),
    ('users_roles',       'edit',       false, 'super_admin'),
    ('organisation',      'create',     true,  'hrd_officer'),
    ('organisation',      'edit',       true,  'hrd_officer'),
    ('organisation',      'deactivate', true,  'hrd_officer')
  ) AS x (resource_code, action, requires_approval, role_code)
  JOIN hr.resources res ON res.resource_code = x.resource_code
  JOIN hr.roles r       ON r.role_code = x.role_code
ON CONFLICT (resource_id, action, approver_role_id) DO NOTHING;

INSERT INTO hr.role_permissions
  (role_id, resource_id, can_view, can_create, can_edit, can_approve, can_export)
SELECT r.id, res.id, true, false, false, true, false
  FROM hr.roles r CROSS JOIN hr.resources res
 WHERE r.role_code = 'hrd_officer'
   AND res.resource_code = 'organisation'
ON CONFLICT (role_id, resource_id) DO NOTHING;

COMMIT;
