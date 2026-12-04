-- 030_report_settings.sql  (specs/41_report_output.md, Contract A and G)
-- Report output parameters and the letter templates. Safe to run twice.
-- Values marked CONFIRM WITH RAKUB are placeholders.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('org_name_en', 'system', 'text', 'Rajshahi Krishi Unnayan Bank', '2000-01-01',
   'Bank name on every report and letter (CONFIRM WITH RAKUB)'),
  ('org_name_bn', 'system', 'text', 'রাজশাহী কৃষি উন্নয়ন ব্যাংক', '2000-01-01',
   'Bank name in Bengali on reports and letters (CONFIRM WITH RAKUB)'),
  ('org_address_en', 'system', 'text', 'Head Office, Rajshahi', '2000-01-01',
   'Address line of the letterhead (CONFIRM WITH RAKUB)'),
  ('org_logo_storage_key', 'system', 'text', '', '2000-01-01',
   'Document store key of the logo for the letterhead; empty = no logo'),
  ('report_email_domains', 'system', 'text', 'rakub.org.bd', '2000-01-01',
   'E-mail domains report files may be sent to, comma separated (CONFIRM WITH RAKUB)'),
  ('report_file_retention_days', 'system', 'integer', '7', '2000-01-01',
   'Days a report file can be downloaded'),
  ('report_max_rows_file', 'system', 'integer', '200000', '2000-01-01',
   'Most rows in one report file'),
  ('report_max_concurrent', 'system', 'integer', '4', '2000-01-01',
   'Report files produced at the same time')
ON CONFLICT DO NOTHING;

INSERT INTO hr.letter_templates (template_code, name_en, source_kind, source_object, resource_code)
VALUES
  ('appointment_letter',      'Appointment letter',          'view', 'hr.v_letter_appointment',         'service_events'),
  ('transfer_order',          'Transfer order',              'view', 'hr.v_letter_transfer',            'transfers'),
  ('release_letter',          'Release letter',              'view', 'hr.v_letter_transfer',            'transfers'),
  ('promotion_order',         'Promotion order',             'view', 'hr.v_letter_promotion',           'promotions'),
  ('prl_sanction',            'PRL sanction',                'view', 'hr.v_letter_prl',                 'superannuation'),
  ('pf_final_grant',          'PF final grant',              'view', 'hr.v_letter_pf_final',            'provident_fund'),
  ('loan_sanction',           'Loan sanction letter',        'view', 'hr.v_letter_loan_sanction',       'loans'),
  ('experience_certificate',  'Experience certificate',      'view', 'hr.v_letter_experience',          'employee_records'),
  ('pay_letter',              'Pay letter',                  'view', 'hr.v_letter_pay',                 'pay_fixation'),
  ('training_order',          'Training order',              'view', 'hr.v_letter_training_order',      'training'),
  ('training_release_letter', 'Training release letter',     'view', 'hr.v_letter_training_nomination', 'training'),
  ('training_certificate',    'Training certificate',        'view', 'hr.v_letter_training_nomination', 'training'),
  ('show_cause',              'Show cause notice',           'view', 'hr.v_letter_show_cause',          'audit_observations'),
  ('payslip',                 'Payslip',                     'view', 'hr.v_letter_payslip',             'payroll_runs'),
  ('tax_certificate',         'Income tax certificate',      'view', 'hr.v_letter_tax_certificate',     'income_tax')
ON CONFLICT (template_code) DO NOTHING;

-- The bank salary file is logged against this catalogue row (spec 41 H); it is produced only
-- by POST /pay-runs/{id}/bank-file, never from the Report Centre list.
INSERT INTO hr.report_catalogue (report_code, name_en, spec_ref, module_code, source_kind, source_object,
                                 resource_code, parameters, output_formats, is_document, is_active, sort_order)
VALUES ('bank_salary_file', 'Bank salary file', '41.H', 'M25', 'function',
        'hr.salary_statement_with_accounts(uuid)', 'payroll_runs', '[]', '{csv}', false, false, 9000)
ON CONFLICT (report_code) DO NOTHING;

COMMIT;
