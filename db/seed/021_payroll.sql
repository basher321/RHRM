-- 021_payroll.sql
-- Payroll starter data for spec 21 (migration 022_payroll_engine). All amounts, formulas
-- and groups are PROVISIONAL until RAKUB confirms them.
--   * Payrolls officers (executive, officer) and staff (staff).
--   * Cycles monthly (normal), off_cycle and bonus; the pay run number sequence (PR-).
--   * The formula variables.
--   * Starter components (code, kind, calc, order):
--       BASIC (earning, formula 'BASIC', 10, paid_days), PERSONAL_PAY (earning, formula
--       'PERSONAL_PAY', 11, paid_days), HOUSE_RENT (earning, formula
--       'ROUND(BASIC * 45 / 100, 100)', 20, paid_days, override_level employee),
--       MEDICAL_ALLOW (earning, fixed 150000, 20), CONVEYANCE (earning, fixed 0, 20,
--       override_level employee), EDUCATION_ALLOW (earning, input, 20), ARREAR (earning,
--       input, 30), PF_EMP (deduction, formula 'ROUND(BASIC * PF_RATE_BPS / 10000, 1)',
--       50, proration none), WELFARE (deduction, fixed 10000, 50), GROUP_INSURANCE
--       (deduction, fixed 5000, 50), REVENUE_STAMP (deduction, fixed 1000, 50, none).
--   * System components (input, order 90, not in any group): LOAN_<TYPE> for every loan
--     type, PF_ADV_REC, RECV_<KIND> for every receivable kind, PAYB_<KIND> for every
--     payable kind, MEDICAL_CLAIM and REWARD.
--   * Groups officers_all and staff_all (one rule with no condition, from 2000-01-01),
--     each with every starter component.
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed), after db/seed/020_loans.sql. Safe to
-- run more than once: existing rows are kept; a version is added only to a component
-- without versions.

BEGIN;

INSERT INTO hr.number_sequences (seq_key, prefix, pad_width, description_en)
VALUES ('pay_run_no', 'PR-', 6, 'Pay run number')
ON CONFLICT (seq_key) DO NOTHING;

INSERT INTO hr.payrolls (payroll_code, name_en, staff_categories, sort_order)
VALUES ('officers', 'Officers payroll', ARRAY['executive', 'officer'], 10),
       ('staff',    'Staff payroll',    ARRAY['staff'],                20)
ON CONFLICT (payroll_code) DO NOTHING;

INSERT INTO hr.pay_cycles (cycle_code, cycle_kind, name_en)
VALUES ('monthly',   'normal',    'Monthly salary'),
       ('off_cycle', 'off_cycle', 'Off-cycle payments'),
       ('bonus',     'bonus',     'Bonuses')
ON CONFLICT (cycle_code) DO NOTHING;

INSERT INTO hr.formula_variables (variable_code, description)
VALUES ('BASIC',           'Basic pay of the month in poisha (on PRL: at PRL start)'),
       ('PERSONAL_PAY',    'Personal pay in poisha'),
       ('GRADE_NO',        'Pay grade number'),
       ('DAYS_IN_PERIOD',  'Calendar days in the pay period'),
       ('PAID_DAYS',       'Days in service in the period minus leave without pay minus half of half-pay leave'),
       ('LWP_DAYS',        'Days of leave without pay in the period'),
       ('HALF_PAY_DAYS',   'Days of half-pay leave in the period'),
       ('WORKING_DAYS',    'Working days in the month (attendance)'),
       ('ATTENDED_DAYS',   'Days attended in the month (attendance)'),
       ('SUBSISTENCE_BPS', 'Subsistence allowance rate while suspended, in bps (10000 when not suspended)'),
       ('IS_SUSPENDED',    '1 when under suspension, otherwise 0'),
       ('PF_RATE_BPS',     'Provident fund contribution rate in bps (0 after PRL start)'),
       ('SERVICE_YEARS',   'Completed years of service at the end of the period'),
       ('AGE_YEARS',       'Age in completed years at the end of the period'),
       ('IS_FEMALE',       '1 for a female employee, otherwise 0'),
       ('OFFICE_LEVEL_HO', '1 when posted at the head office, otherwise 0'),
       ('PERIOD_MONTH',    'Month number (1-12) of the end of the period')
ON CONFLICT (variable_code) DO NOTHING;

-- Starter components and their versions.
INSERT INTO hr.pay_components (component_code, name_en, component_kind, is_taxable, payslip_order)
VALUES ('BASIC',           'Basic pay',            'earning',   true,  10),
       ('PERSONAL_PAY',    'Personal pay',         'earning',   true,  11),
       ('HOUSE_RENT',      'House rent allowance', 'earning',   true,  20),
       ('MEDICAL_ALLOW',   'Medical allowance',    'earning',   false, 21),
       ('CONVEYANCE',      'Conveyance allowance', 'earning',   false, 22),
       ('EDUCATION_ALLOW', 'Education allowance',  'earning',   false, 23),
       ('ARREAR',          'Arrear',               'earning',   true,  30),
       ('PF_EMP',          'Provident fund',       'deduction', false, 50),
       ('WELFARE',         'Welfare fund',         'deduction', false, 51),
       ('GROUP_INSURANCE', 'Group insurance',      'deduction', false, 52),
       ('REVENUE_STAMP',   'Revenue stamp',        'deduction', false, 53)
ON CONFLICT (component_code) DO NOTHING;

INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, fixed_poisha, formula,
                                       processing_order, proration, override_level)
SELECT c.id, DATE '2000-01-01', v.calc, v.fixed, v.formula, v.ord, v.pror, v.ovr
  FROM (VALUES ('BASIC',           'formula', NULL::bigint, 'BASIC',                                  10, 'paid_days', 'none'),
               ('PERSONAL_PAY',    'formula', NULL,         'PERSONAL_PAY',                           11, 'paid_days', 'none'),
               ('HOUSE_RENT',      'formula', NULL,         'ROUND(BASIC * 45 / 100, 100)',           20, 'paid_days', 'employee'),
               ('MEDICAL_ALLOW',   'fixed',   150000,       NULL,                                     20, 'paid_days', 'none'),
               ('CONVEYANCE',      'fixed',   0,            NULL,                                     20, 'paid_days', 'employee'),
               ('EDUCATION_ALLOW', 'input',   NULL,         NULL,                                     20, 'none',      'none'),
               ('ARREAR',          'input',   NULL,         NULL,                                     30, 'none',      'none'),
               ('PF_EMP',          'formula', NULL,         'ROUND(BASIC * PF_RATE_BPS / 10000, 1)',  50, 'none',      'none'),
               ('WELFARE',         'fixed',   10000,        NULL,                                     50, 'paid_days', 'none'),
               ('GROUP_INSURANCE', 'fixed',   5000,         NULL,                                     50, 'paid_days', 'none'),
               ('REVENUE_STAMP',   'fixed',   1000,         NULL,                                     50, 'none',      'none'))
       AS v (code, calc, fixed, formula, ord, pror, ovr)
  JOIN hr.pay_components c ON c.component_code = v.code
 WHERE NOT EXISTS (SELECT 1 FROM hr.pay_component_versions x WHERE x.component_id = c.id);

-- System components (amounts come from the system lines of the calculation).
INSERT INTO hr.pay_components (component_code, name_en, component_kind, payslip_order)
SELECT 'LOAN_' || upper(t.loan_type_code), 'Loan installment: ' || t.name_en, 'deduction', 60
  FROM hr.loan_types t
UNION ALL
SELECT * FROM (VALUES
  ('PF_ADV_REC',                     'PF advance recovery',                   'deduction', 61),
  ('RECV_ADVANCE_SALARY',            'Recovery: salary advance',              'deduction', 70),
  ('RECV_ADVANCE_TA',                'Recovery: TA advance',                  'deduction', 70),
  ('RECV_ADVANCE_MISC',              'Recovery: miscellaneous advance',       'deduction', 70),
  ('RECV_AUDIT_OBJECTION_CLAIM',     'Recovery: audit objection claim',       'deduction', 70),
  ('RECV_DISCIPLINARY_CLAIM',        'Recovery: disciplinary claim',          'deduction', 70),
  ('RECV_INCOME_TAX_CLAIM',          'Recovery: income tax claim',            'deduction', 70),
  ('PAYB_SALARY',                    'Payable: salary',                       'earning',   40),
  ('PAYB_TA_BILL',                   'Payable: TA bill',                      'earning',   40),
  ('PAYB_MISC',                      'Payable: miscellaneous',                'earning',   40),
  ('PAYB_AUDIT_OBJECTION_DISPOSAL',  'Payable: audit objection disposal',     'earning',   40),
  ('PAYB_INCOME_TAX',                'Payable: income tax refund',            'earning',   40),
  ('MEDICAL_CLAIM',                  'Medical claim reimbursement',           'earning',   41),
  ('REWARD',                         'Reward',                                'earning',   42)
) AS s (code, name, kind, ord)
ON CONFLICT (component_code) DO NOTHING;

INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, processing_order, proration)
SELECT c.id, DATE '2000-01-01', 'input', 90, 'none'
  FROM hr.pay_components c
 WHERE (c.component_code LIKE 'LOAN\_%' OR c.component_code LIKE 'RECV\_%' OR c.component_code LIKE 'PAYB\_%'
        OR c.component_code IN ('PF_ADV_REC', 'MEDICAL_CLAIM', 'REWARD'))
   AND NOT EXISTS (SELECT 1 FROM hr.pay_component_versions x WHERE x.component_id = c.id);

-- Groups with a rule that has no condition, and every starter component.
INSERT INTO hr.pay_groups (group_code, name_en, payroll_id)
SELECT 'officers_all', 'All officers', p.id FROM hr.payrolls p WHERE p.payroll_code = 'officers'
UNION ALL
SELECT 'staff_all', 'All staff', p.id FROM hr.payrolls p WHERE p.payroll_code = 'staff'
ON CONFLICT (group_code) DO NOTHING;

INSERT INTO hr.pay_group_rules (group_id, effective_from)
SELECT g.id, DATE '2000-01-01'
  FROM hr.pay_groups g
 WHERE g.group_code IN ('officers_all', 'staff_all')
   AND NOT EXISTS (SELECT 1 FROM hr.pay_group_rules r WHERE r.group_id = g.id);

INSERT INTO hr.pay_group_components (group_id, component_id)
SELECT g.id, c.id
  FROM hr.pay_groups g
 CROSS JOIN hr.pay_components c
 WHERE g.group_code IN ('officers_all', 'staff_all')
   AND c.component_code IN ('BASIC', 'PERSONAL_PAY', 'HOUSE_RENT', 'MEDICAL_ALLOW', 'CONVEYANCE', 'EDUCATION_ALLOW',
                            'ARREAR', 'PF_EMP', 'WELFARE', 'GROUP_INSURANCE', 'REVENUE_STAMP')
ON CONFLICT (group_id, component_id) DO NOTHING;

COMMIT;
