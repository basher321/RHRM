-- First install on Railway only (spec 48, run by deploy/railway_setup.sh as rakub_owner).
-- Creates the active Head Office the legacy import and the office screens need, when
-- there is no head office yet. Rename it on the Offices screen afterwards.
INSERT INTO hr.offices (office_code, name_en, office_level, is_active, is_sample)
SELECT 'HO-0001', 'Head Office', 'head_office', true, false
 WHERE NOT EXISTS (SELECT 1 FROM hr.offices WHERE office_level = 'head_office');
