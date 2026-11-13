-- 101_sample_offices.sql
-- SAMPLE offices and departments for development only. Not real RAKUB data.
-- Every row has is_sample = true, a code starting with SMP- (except HO-0001, fixed
-- by spec 02) and a name ending in "(Sample)".
-- Run as rakub_owner (db/tools/migrate.ps1 -Sample), after db/seed/002_geography.sql.
-- Safe to run more than once: rows whose code already exists are skipped.
-- (NOT EXISTS is used instead of ON CONFLICT because the hierarchy trigger runs
-- before conflict detection and would reject a second head office.)

BEGIN;

-- Head Office
INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id, is_sample)
SELECT 'HO-0001', 'Head Office, Rajshahi (Sample)', 'head_office', NULL,
       (SELECT id FROM hr.geo_districts WHERE code = 'DS-81'), true
 WHERE NOT EXISTS (SELECT 1 FROM hr.offices WHERE office_code = 'HO-0001');

-- Divisions and the divisional audit office, under Head Office
INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id, is_sample)
SELECT v.code, v.name_en, v.level,
       (SELECT id FROM hr.offices WHERE office_code = 'HO-0001'),
       (SELECT id FROM hr.geo_districts WHERE code = v.district),
       true
  FROM (VALUES
    ('SMP-DV-01', 'Rajshahi Division (Sample)',          'division',  'DS-81'),
    ('SMP-DV-02', 'Rangpur Division (Sample)',           'division',  'DS-85'),
    ('SMP-DA-01', 'Divisional Audit Office (Sample)',    'div_audit', 'DS-81')
  ) AS v (code, name_en, level, district)
 WHERE NOT EXISTS (SELECT 1 FROM hr.offices o WHERE o.office_code = v.code);

-- Zones (2 per division) and zonal audit offices (under the divisional audit office)
INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id, is_sample)
SELECT v.code, v.name_en, v.level,
       (SELECT id FROM hr.offices WHERE office_code = v.parent_code),
       (SELECT id FROM hr.geo_districts WHERE code = v.district),
       true
  FROM (VALUES
    ('SMP-ZN-01', 'Bogura Zone (Sample)',                'zone',       'SMP-DV-01', 'DS-10'),
    ('SMP-ZN-02', 'Rajshahi Zone (Sample)',              'zone',       'SMP-DV-01', 'DS-81'),
    ('SMP-ZN-03', 'Rangpur Zone (Sample)',               'zone',       'SMP-DV-02', 'DS-85'),
    ('SMP-ZN-04', 'Dinajpur Zone (Sample)',              'zone',       'SMP-DV-02', 'DS-27'),
    ('SMP-ZA-01', 'Zonal Audit Office Bogura (Sample)',  'zone_audit', 'SMP-DA-01', 'DS-10'),
    ('SMP-ZA-02', 'Zonal Audit Office Rangpur (Sample)', 'zone_audit', 'SMP-DA-01', 'DS-85')
  ) AS v (code, name_en, level, parent_code, district)
 WHERE NOT EXISTS (SELECT 1 FROM hr.offices o WHERE o.office_code = v.code);

-- Branches (2 per zone)
INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id, is_sample)
SELECT v.code, v.name_en, 'branch',
       (SELECT id FROM hr.offices WHERE office_code = v.parent_code),
       (SELECT id FROM hr.geo_districts WHERE code = v.district),
       true
  FROM (VALUES
    ('SMP-BR-01', 'Sherpur Branch (Sample)',    'SMP-ZN-01', 'DS-10'),
    ('SMP-BR-02', 'Shibganj Branch (Sample)',   'SMP-ZN-01', 'DS-10'),
    ('SMP-BR-03', 'Godagari Branch (Sample)',   'SMP-ZN-02', 'DS-81'),
    ('SMP-BR-04', 'Puthia Branch (Sample)',     'SMP-ZN-02', 'DS-81'),
    ('SMP-BR-05', 'Mithapukur Branch (Sample)', 'SMP-ZN-03', 'DS-85'),
    ('SMP-BR-06', 'Pirganj Branch (Sample)',    'SMP-ZN-03', 'DS-85'),
    ('SMP-BR-07', 'Birampur Branch (Sample)',   'SMP-ZN-04', 'DS-27'),
    ('SMP-BR-08', 'Parbatipur Branch (Sample)', 'SMP-ZN-04', 'DS-27')
  ) AS v (code, name_en, parent_code, district)
 WHERE NOT EXISTS (SELECT 1 FROM hr.offices o WHERE o.office_code = v.code);

-- Departments at Head Office
INSERT INTO hr.departments (dept_code, name_en, office_id, is_sample)
SELECT v.code, v.name_en, (SELECT id FROM hr.offices WHERE office_code = 'HO-0001'), true
  FROM (VALUES
    ('SMP-HRD',      'HRD (Sample)'),
    ('SMP-ICC',      'ICC (Sample)'),
    ('SMP-MVC',      'MVC (Sample)'),
    ('SMP-LAD-1',    'LAD-1 (Sample)'),
    ('SMP-ICT',      'ICT (Sample)'),
    ('SMP-ACCOUNTS', 'Accounts (Sample)')
  ) AS v (code, name_en)
 WHERE NOT EXISTS (SELECT 1 FROM hr.departments d WHERE d.dept_code = v.code);

COMMIT;
