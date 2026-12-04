-- 022_salary_bonus_tax.sql
-- Starter data for step 22 (migration 027_salary_bonus_tax). All amounts and rules are
-- PROVISIONAL until RAKUB confirms them (CONFIRM WITH RAKUB).
--   * Parameter lunch_subsidy_per_day_poisha 20000 (Tk 200 per attended day) and the
--     formula variable LUNCH_RATE.
--   * Components: LUNCH_SUBSIDY (earning, formula ATTENDED_DAYS * LUNCH_RATE, in the
--     officers_all and staff_all groups); INCOME_TAX (deduction; computed by the engine;
--     NOT in any group until RAKUB enters the tax tables and adds it); BONUS_FESTIVAL,
--     BONUS_BOISHAKHI, BONUS_LFA, BONUS_INCENTIVE, BONUS_EX_GRATIA (earnings paid by
--     bonus runs; not in any group).
--   * Bonus types: festival (1 basic, 6 months of service), boishakhi (20% of basic,
--     6 months), lfa (1 basic, 12 months, once per fiscal year), incentive and ex_gratia
--     (input amounts).
--   * The T.A. bill number sequence (TA-) and DA rates per day by grade.
--   * No tax years: RAKUB enters the slabs and rules of each fiscal year.
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed), after db/seed/021_payroll.sql. Safe to
-- run more than once.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('lunch_subsidy_per_day_poisha', 'financial', 'poisha', '20000', '2000-01-01',
   'Lunch subsidy per attended day in poisha (placeholder: CONFIRM WITH RAKUB)')
ON CONFLICT DO NOTHING;

INSERT INTO hr.formula_variables (variable_code, description)
VALUES ('LUNCH_RATE', 'Lunch subsidy per attended day in poisha (parameter lunch_subsidy_per_day_poisha)')
ON CONFLICT (variable_code) DO NOTHING;

INSERT INTO hr.pay_components (component_code, name_en, component_kind, is_taxable, payslip_order)
VALUES ('LUNCH_SUBSIDY',   'Lunch subsidy',     'earning',   false, 24),
       ('INCOME_TAX',      'Income tax (TDS)',  'deduction', false, 55),
       ('BONUS_FESTIVAL',  'Festival bonus',    'earning',   true,  45),
       ('BONUS_BOISHAKHI', 'Boishakhi allowance', 'earning', true,  45),
       ('BONUS_LFA',       'Leave fare assistance', 'earning', true, 45),
       ('BONUS_INCENTIVE', 'Incentive bonus',   'earning',   true,  45),
       ('BONUS_EX_GRATIA', 'Ex-gratia',         'earning',   true,  45)
ON CONFLICT (component_code) DO NOTHING;

INSERT INTO hr.pay_component_versions (component_id, effective_from, calc_type, formula, processing_order, proration)
SELECT c.id, DATE '2000-01-01', v.calc, v.formula, v.ord, 'none'
  FROM (VALUES ('LUNCH_SUBSIDY',   'formula', 'ATTENDED_DAYS * LUNCH_RATE', 25),
               ('INCOME_TAX',      'input',   NULL,                         95),
               ('BONUS_FESTIVAL',  'input',   NULL,                         90),
               ('BONUS_BOISHAKHI', 'input',   NULL,                         90),
               ('BONUS_LFA',       'input',   NULL,                         90),
               ('BONUS_INCENTIVE', 'input',   NULL,                         90),
               ('BONUS_EX_GRATIA', 'input',   NULL,                         90)) AS v (code, calc, formula, ord)
  JOIN hr.pay_components c ON c.component_code = v.code
 WHERE NOT EXISTS (SELECT 1 FROM hr.pay_component_versions x WHERE x.component_id = c.id);

INSERT INTO hr.pay_group_components (group_id, component_id)
SELECT g.id, c.id
  FROM hr.pay_groups g
 CROSS JOIN hr.pay_components c
 WHERE g.group_code IN ('officers_all', 'staff_all')
   AND c.component_code = 'LUNCH_SUBSIDY'
ON CONFLICT (group_id, component_id) DO NOTHING;

INSERT INTO hr.bonus_types (bonus_code, name_en, component_code, amount_basis, basic_multiple_bps,
                            min_service_months, once_per_fiscal_year)
VALUES ('festival',  'Festival bonus',        'BONUS_FESTIVAL',  'basic_multiple', 10000, 6,  false),
       ('boishakhi', 'Boishakhi allowance',   'BONUS_BOISHAKHI', 'basic_multiple', 2000,  6,  false),
       ('lfa',       'Leave fare assistance', 'BONUS_LFA',       'basic_multiple', 10000, 12, true),
       ('incentive', 'Incentive bonus',       'BONUS_INCENTIVE', 'input',          NULL,  0,  false),
       ('ex_gratia', 'Ex-gratia',             'BONUS_EX_GRATIA', 'input',          NULL,  0,  false)
ON CONFLICT (bonus_code) DO NOTHING;

INSERT INTO hr.number_sequences (seq_key, prefix, pad_width, description_en)
VALUES ('ta_bill_no', 'TA-', 6, 'T.A. bill number')
ON CONFLICT (seq_key) DO NOTHING;

-- DA per day by grade (placeholders: CONFIRM WITH RAKUB). Added only when no rate exists.
INSERT INTO hr.ta_da_rates (grade_from, grade_to, da_per_day_poisha, effective_from)
SELECT v.gf, v.gt, v.amt, DATE '2000-01-01'
  FROM (VALUES (1, 5, 150000), (6, 9, 100000), (10, 16, 75000), (17, 20, 60000)) AS v (gf, gt, amt)
 WHERE NOT EXISTS (SELECT 1 FROM hr.ta_da_rates);

COMMIT;
