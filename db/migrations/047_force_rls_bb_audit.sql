-- 047_force_rls_bb_audit.sql
-- Fix: migration 044 enabled row-level security on hr.bb_audit_statements but did not
-- FORCE it, so hr.assert_rls_conventions() failed. The policies are unchanged (owner_all
-- already lets functions owned by rakub_owner work across offices).
-- UTF-8 without a byte-order mark.

BEGIN;

ALTER TABLE hr.bb_audit_statements FORCE ROW LEVEL SECURITY;

SELECT hr.assert_rls_conventions();

COMMIT;
