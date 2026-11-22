-- 017_audit.sql
-- Number sequences for spec 17 (migration 021_discipline_audit): audit_no and
-- show_cause_no.
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.

BEGIN;

INSERT INTO hr.number_sequences (seq_key, prefix, pad_width, description_en)
VALUES ('audit_no',      'AUD-', 6, 'Audit number'),
       ('show_cause_no', 'SC-',  6, 'Show cause number')
ON CONFLICT (seq_key) DO NOTHING;

COMMIT;
