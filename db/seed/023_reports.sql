-- 023_reports.sql
-- Parameters, the report catalogue and the ad-hoc datasets for specs/23
-- (migration 023_reports_final).
-- Run as rakub_owner (db/tools/migrate.ps1 -Seed). Safe to run more than once.
--
-- The number sequence authorised_signature_no already exists (step 01, empty prefix,
-- pad 5); it is reused unchanged - the 'S-' prefix is added by the authorised signature
-- trigger, giving 'S-NNNNN'.
--
-- Report catalogue: one row per report named in item 25 of the source specification -
-- 25.a to 25.s (spec_ref '25.a' ... '25.s') and every name in the 25.t "Others Reports"
-- list (spec_ref '25.t: <name exactly as in the source>'). The 25.t list is the one in
-- the original copy of the source (81 names; the customized copy lacks the last one).
-- Two names contain an en dash (U+2013); they are written as U&'...\2013...' so this
-- file stays plain ASCII while the stored names match the source.
-- "Employee Job Duration in Same Division" has no catalogue row: neither an earlier step
-- nor spec 23 C provides a source for it (open point G4).
-- Some sources belong to steps 16, 17, 21 and 22; hr.report_coverage() lists any that
-- do not exist yet.
--
-- The ad-hoc datasets 'pay_run_employees' (hr.v_salary_statement, step 22) and
-- 'audit_observations' (hr.v_internal_audit_register, step 17) need those views; the
-- column names used here must be the names those steps give their views.

BEGIN;

INSERT INTO hr.system_parameters
  (param_key, category, value_type, param_value, effective_from, description_en)
VALUES
  ('probation_months', 'functional', 'integer', '12', '2000-01-01',
   'Months from joining to confirmation (CONFIRM WITH RAKUB)'),
  ('adhoc_max_rows', 'functional', 'integer', '10000', '2000-01-01',
   'Maximum rows an ad-hoc report returns')
ON CONFLICT DO NOTHING;

-- =====================================================================================
-- Report catalogue
-- =====================================================================================

WITH p (k, j) AS (
  VALUES
    ('none',       '[]'::jsonb),
    ('office',     '[{"name":"office","type":"office","required":false}]'),
    ('employee',   '[{"name":"employee","type":"employee","required":true}]'),
    ('emp_office', '[{"name":"employee","type":"employee","required":false},{"name":"office","type":"office","required":false}]'),
    ('as_of',      '[{"name":"as_of","type":"date","required":true}]'),
    ('as_of_opt',  '[{"name":"as_of","type":"date","required":false}]'),
    ('range',      '[{"name":"period","type":"date_range","required":true}]'),
    ('range_off',  '[{"name":"period","type":"date_range","required":true},{"name":"office","type":"office","required":false}]'),
    ('emp_range',  '[{"name":"employee","type":"employee","required":true},{"name":"period","type":"date_range","required":true}]'),
    ('month',      '[{"name":"month","type":"month","required":true}]'),
    ('month_off',  '[{"name":"month","type":"month","required":true},{"name":"office","type":"office","required":false}]'),
    ('emp_month',  '[{"name":"employee","type":"employee","required":true},{"name":"month","type":"month","required":true}]'),
    ('fy',         '[{"name":"fiscal_year","type":"fiscal_year","required":true}]'),
    ('fy_off',     '[{"name":"fiscal_year","type":"fiscal_year","required":true},{"name":"office","type":"office","required":false}]'),
    ('emp_fy',     '[{"name":"employee","type":"employee","required":false},{"name":"fiscal_year","type":"fiscal_year","required":true}]'),
    ('adhoc',      '[{"name":"dataset","type":"text","required":true},{"name":"definition","type":"text","required":true}]')
),
r (report_code, name_en, spec_ref, module_code, source_kind, source_object, resource_code, pk, is_document,
   formats, sort_order) AS (
  VALUES
    -- 25.a - 25.s
    ('r25a', 'Employees Data ( All data)', '25.a', 'M01', 'view', 'hr.v_employee_master', 'employee_records', 'office', false, NULL::text, 10),
    ('r25b', 'Employees Class (Permanent/Temporary/Out Sourcing /Daily Basis/Contractual/ Deputation/Attachment/Adhoc/Others)', '25.b', 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 20),
    ('r25c', 'Name of  Designation (MD/DMD/GM/DGM/AGM/ SPO/PO/SO/Officer/others)', '25.c', 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 30),
    ('r25d', 'Name of Post (DAO/ZM/ZAO/ Manager/2nd Officer/Others)', '25.d', 'M01', 'view', 'hr.v_post_wise_statement', 'employee_records', 'office', false, NULL, 40),
    ('r25e', 'Status (Employed/Resigned/PRL/Retirement/Self Retirement/Terminated/Force Terminated/ Provisional Terminated/ Dismissed/Others)', '25.e', 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 50),
    ('r25f', 'Personal File No. (Year of Birth + Year of Joining +Post Code + File No.)', '25.f', 'M01', 'view', 'hr.v_employee_list', 'employee_records', 'office', false, NULL, 60),
    ('r25g', 'Auto PF No.', '25.g', 'M16', 'view', 'hr.v_pf_index_register', 'provident_fund', 'office', false, NULL, 70),
    ('r25h', 'Auto Authorized Signature No. (With cancel)', '25.h', 'M01', 'view', 'hr.v_authorised_signatures', 'employee_records', 'office', false, NULL, 80),
    ('r25i', 'Tenure Sheet', '25.i', 'M03', 'view', 'hr.v_tenure_sheet', 'employee_records', 'emp_office', false, NULL, 90),
    ('r25j', 'Employees Access Monitoring by Attendance', '25.j', 'M10', 'view', 'hr.v_daily_attendance', 'attendance', 'range_off', false, NULL, 100),
    ('r25k', 'Employees Training Status', '25.k', 'M11', 'view', 'hr.v_employee_training_status', 'training', 'emp_office', false, NULL, 110),
    ('r25l', 'PF Statement', '25.l', 'M16', 'view', 'hr.v_pf_statement', 'provident_fund', 'emp_office', false, NULL, 120),
    ('r25m', 'Loan Statement', '25.m', 'M21', 'view', 'hr.v_loan_statement', 'loans', 'emp_office', false, NULL, 130),
    ('r25n', 'Training', '25.n', 'M11', 'view', 'hr.v_employee_training_history', 'training', 'emp_office', false, NULL, 140),
    ('r25o', 'Special Achievement& Reword', '25.o', 'M13', 'view', 'hr.v_achievements', 'rewards', 'emp_office', false, NULL, 150),
    ('r25p', 'Compliant/Audit observation/Charge sheet/ Show Cause/Others', '25.p', 'M24', 'view', 'hr.v_discipline_case_report', 'disciplinary_cases', 'range_off', false, NULL, 160),
    ('r25q', 'All other reports related to Module as per requirement', '25.q', 'M26', 'function', 'hr.run_adhoc_report(jsonb,text)', 'adhoc_reports', 'adhoc', false, NULL, 170),
    ('r25r', 'Disciplinary Action Taken', '25.r', 'M24', 'view', 'hr.v_disciplinary_action_taken', 'disciplinary_cases', 'range_off', false, NULL, 180),
    ('r25s', 'Retired Employees Liabilities/Loan Report', '25.s', 'M15', 'view', 'hr.v_retired_liabilities', 'audit_observations', 'office', false, NULL, 190),
    -- 25.t Others Reports (spec_ref = '25.t: ' || name_en)
    ('r25t01', 'Employee Master Full Details', NULL, 'M01', 'view', 'hr.v_employee_master', 'employee_records', 'office', false, NULL, 1001),
    ('r25t02', 'Employee Service Record', NULL, 'M03', 'function', 'hr.service_book(uuid)', 'service_events', 'employee', false, NULL, 1002),
    ('r25t03', 'Employee Personal info & Service Record', NULL, 'M03', 'function', 'hr.service_book(uuid)', 'service_events', 'employee', true, NULL, 1003),
    ('r25t04', 'Male/Female Employee List', NULL, 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 1004),
    ('r25t05', 'Blood Group Wise Employee List', NULL, 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 1005),
    ('r25t06', 'Status wise Employee list', NULL, 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 1006),
    ('r25t07', 'Division Wise Employee List', NULL, 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 1007),
    ('r25t08', 'Dist. Zone Wise Employee List', NULL, 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 1008),
    ('r25t09', 'Employee Job Duration In Present Place', NULL, 'M04', 'function', 'hr.long_stay_employees(date,integer)', 'transfers', 'as_of_opt', false, NULL, 1009),
    ('r25t10', 'Employee Job Duration In Same Position', NULL, 'M01', 'view', 'hr.v_duration_current_designation', 'employee_records', 'office', false, NULL, 1010),
    ('r25t11', 'Branch Wise Employee List', NULL, 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 1011),
    ('r25t12', 'Geographical Employee List', NULL, 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 1012),
    ('r25t13', 'Joining Employee List (Particular Date Range)', NULL, 'M02', 'function', 'hr.joining_list(date,date)', 'employee_records', 'range', false, NULL, 1013),
    ('r25t15', 'Experience Certificate', NULL, 'M01', 'view', 'hr.v_experience_certificate', 'employee_records', 'employee', true, NULL, 1015),
    ('r25t16', 'Month Wise Confirmation Due List', NULL, 'M01', 'function', 'hr.confirmation_due_list(date)', 'employee_records', 'month', false, NULL, 1016),
    ('r25t17', 'Active Employee List', NULL, 'M01', 'view', 'hr.v_active_employee_list', 'employee_records', 'office', false, NULL, 1017),
    ('r25t18', 'Employee List As On Date', NULL, 'M01', 'function', 'hr.employee_list_as_on(date)', 'employee_records', 'as_of', false, NULL, 1018),
    ('r25t19', 'Year wise resigned EMP List', NULL, 'M03', 'view', 'hr.v_resigned_by_year', 'service_events', 'office', false, NULL, 1019),
    ('r25t20', 'Employee Wise No. of Increment Report', NULL, 'M09', 'view', 'hr.v_increment_count', 'pay_fixation', 'office', false, NULL, 1020),
    ('r25t21', 'Interview Call For Conf. / Promotion', NULL, 'M05', 'view', 'hr.v_promotion_information_sheet', 'promotions', 'none', true, NULL, 1021),
    ('r25t22', 'Conf./Promotion Interview Report (Excel)', NULL, 'M05', 'view', 'hr.v_promotion_information_sheet', 'promotions', 'none', false, '{screen,xlsx}', 1022),
    ('r25t23', 'Type Wise PR/IN/CF/Others Entry Report', NULL, 'M09', 'view', 'hr.v_pay_entry_types', 'pay_fixation', 'range', false, NULL, 1023),
    ('r25t24', 'Basic Pay Fixation Sheet', NULL, 'M09', 'view', 'hr.v_pay_fixation_sheet', 'pay_fixation', 'office', false, NULL, 1024),
    ('r25t25', 'Due Increment Employee List', NULL, 'M09', 'view', 'hr.v_due_increments', 'pay_fixation', 'office', false, NULL, 1025),
    ('r25t26', 'Letter of NP/IN/PR', NULL, 'M09', 'view', 'hr.v_pay_letter_data', 'pay_fixation', 'employee', true, NULL, 1026),
    ('r25t27', 'Initial/Current Basic And Increment Amount', NULL, 'M09', 'view', 'hr.v_basic_initial_current', 'pay_fixation', 'office', false, NULL, 1027),
    ('r25t28', 'Basic And Initial Basic of NPS', NULL, 'M09', 'view', 'hr.v_nps_basic', 'pay_fixation', 'office', false, NULL, 1028),
    ('r25t29', 'Comparison Before NPS Process', NULL, 'M09', 'view', 'hr.v_nps_comparison', 'pay_fixation', 'none', false, NULL, 1029),
    ('r25t30', 'Status Wise Transfer History', NULL, 'M04', 'view', 'hr.v_transfer_history', 'transfers', 'range', false, NULL, 1030),
    ('r25t31', 'Employee Wise Leave Application', NULL, 'M14', 'view', 'hr.v_leave_applications', 'leave', 'emp_office', false, NULL, 1031),
    ('r25t32', 'Employee Wise Leave Balance Report', NULL, 'M14', 'view', 'hr.v_leave_balances', 'leave', 'employee', false, NULL, 1032),
    ('r25t33', 'Leave History Report(Without/With Pay)', NULL, 'M14', 'view', 'hr.v_leave_history', 'leave', 'emp_office', false, NULL, 1033),
    ('r25t34', 'Leave Balance Report', NULL, 'M14', 'view', 'hr.v_leave_balances', 'leave', 'office', false, NULL, 1034),
    ('r25t35', 'Month Wise Privilege Report', NULL, 'M14', 'view', 'hr.v_privilege_leave_monthly', 'leave', 'month_off', false, NULL, 1035),
    ('r25t36', 'Online APA Form', NULL, 'M07', 'view', 'hr.v_acr_status', 'acr', 'employee', true, NULL, 1036),
    ('r25t37', 'Annual Confidential Report(ACR)', NULL, 'M07', 'view', 'hr.v_acr_status', 'acr', 'employee', true, NULL, 1037),
    ('r25t38', 'ACR Evaluation Report', NULL, 'M07', 'view', 'hr.v_acr_status', 'acr', 'office', false, NULL, 1038),
    ('r25t39', 'ACR Report(Without Rating )', NULL, 'M07', 'view', 'hr.v_acr_without_rating', 'acr', 'office', false, NULL, 1039),
    ('r25t40', 'ACR Not Fill Up Employee List', NULL, 'M07', 'view', 'hr.v_acr_not_filled', 'acr', 'office', false, NULL, 1040),
    ('r25t41', 'ACR Evaluation Due Report', NULL, 'M07', 'view', 'hr.v_acr_evaluation_due', 'acr', 'office', false, NULL, 1041),
    ('r25t42', 'ACR Request Enquiry Form', NULL, 'M07', 'view', 'hr.v_acr_status', 'acr', 'employee', true, NULL, 1042),
    ('r25t43', 'ACR Status Enquiry & Run Report', NULL, 'M07', 'view', 'hr.v_acr_status', 'acr', 'office', false, NULL, 1043),
    ('r25t44', 'Employee Details Like ACR Front page', NULL, 'M07', 'view', 'hr.v_acr_front_page', 'acr', 'employee', true, NULL, 1044),
    ('r25t45', 'Organogram wise Head Office & Branch Standard Manpower', NULL, 'M06', 'view', 'hr.v_manpower_position', 'organisation', 'office', false, NULL, 1045),
    ('r25t46', 'Daily Attendance Single Employee', NULL, 'M10', 'view', 'hr.v_daily_attendance', 'attendance', 'emp_range', false, NULL, 1046),
    ('r25t47', 'Monthly Attendance Multiple Employees', NULL, 'M10', 'view', 'hr.v_monthly_attendance', 'attendance', 'month_off', false, NULL, 1047),
    ('r25t48', 'Multiple Log Entry', NULL, 'M10', 'view', 'hr.v_punch_log', 'attendance', 'emp_range', false, NULL, 1048),
    ('r25t49', 'Employee Attendance Monthly', NULL, 'M10', 'view', 'hr.v_monthly_attendance', 'attendance', 'emp_month', false, NULL, 1049),
    ('r25t50', 'Late & Absent Employee List', NULL, 'M10', 'view', 'hr.v_late_absent', 'attendance', 'range_off', false, NULL, 1050),
    ('r25t51', 'Date Range Wise Summery Attendance Report', NULL, 'M10', 'function', 'hr.attendance_summary(date,date,uuid)', 'attendance', 'range_off', false, NULL, 1051),
    ('r25t52', U&'Daily/Date Range wise Early Exit \2013 Single Employee', NULL, 'M10', 'view', 'hr.v_early_exit', 'attendance', 'emp_range', false, NULL, 1052),
    ('r25t53', U&'Daily/Date Range wise Early Exit \2013 Division/Dept./Function', NULL, 'M10', 'view', 'hr.v_early_exit', 'attendance', 'range_off', false, NULL, 1053),
    ('r25t54', 'Employee wise Training Statement', NULL, 'M11', 'view', 'hr.v_employee_training_history', 'training', 'employee', false, NULL, 1054),
    ('r25t55', 'Course Name Wise Training', NULL, 'M11', 'view', 'hr.v_course_wise_training', 'training', 'fy', false, NULL, 1055),
    ('r25t56', 'Employee Ageing Report', NULL, 'M01', 'view', 'hr.v_employee_ageing', 'employee_records', 'office', false, NULL, 1056),
    ('r25t57', 'Current Manpower Position Employee Wise', NULL, 'M06', 'view', 'hr.v_post_wise_statement', 'employee_records', 'office', false, NULL, 1057),
    ('r25t58', 'Year Wise Employee Growth', NULL, 'M01', 'view', 'hr.v_employee_growth_by_year', 'employee_records', 'none', false, NULL, 1058),
    ('r25t59', 'Employee Wise Duration at Current Designation', NULL, 'M01', 'view', 'hr.v_duration_current_designation', 'employee_records', 'office', false, NULL, 1059),
    ('r25t60', 'Increment/Promotion Year Wise', NULL, 'M09', 'view', 'hr.v_increment_promotion_by_year', 'pay_fixation', 'fy', false, NULL, 1060),
    ('r25t61', 'Employment History', NULL, 'M03', 'view', 'hr.v_employment_history', 'service_events', 'employee', false, NULL, 1061),
    ('r25t62', 'Designation Wise Summery of Employee', NULL, 'M01', 'view', 'hr.v_designation_summary', 'employee_records', 'none', false, NULL, 1062),
    ('r25t63', 'Year Wise Employee Retirement List', NULL, 'M19', 'view', 'hr.v_retirement_by_year', 'employee_records', 'office', false, NULL, 1063),
    ('r25t64', 'Gratuity Provision List', NULL, 'M19', 'view', 'hr.v_gratuity_provision', 'superannuation', 'office', false, NULL, 1064),
    ('r25t65', 'Functional Grade wise Manpower (Branch)', NULL, 'M06', 'view', 'hr.v_grade_manpower_branch', 'employee_records', 'office', false, NULL, 1065),
    ('r25t66', 'Functional Grade wise Manpower (H.O)', NULL, 'M06', 'view', 'hr.v_grade_manpower_ho', 'employee_records', 'none', false, NULL, 1066),
    ('r25t67', 'Employee Leave Encashment Report', NULL, 'M19', 'view', 'hr.v_leave_encashment_register', 'superannuation', 'office', false, NULL, 1067),
    ('r25t68', 'Travelling Bill Report', NULL, 'M22', 'view', 'hr.v_travelling_bill_report', 'salary_allowances', 'range_off', false, NULL, 1068),
    ('r25t69', 'Employee LFA List', NULL, 'M22', 'view', 'hr.v_lfa_list', 'salary_allowances', 'fy_off', false, NULL, 1069),
    ('r25t70', 'Employee Bonus List', NULL, 'M22', 'view', 'hr.v_bonus_list', 'salary_allowances', 'fy_off', false, NULL, 1070),
    ('r25t71', 'Yearly Tax Certificate Report', NULL, 'M23', 'view', 'hr.v_yearly_tax_certificate', 'income_tax', 'emp_fy', false, NULL, 1071),
    ('r25t72', 'Month Wise Employee Tax History', NULL, 'M23', 'view', 'hr.v_monthly_tax_history', 'income_tax', 'emp_fy', false, NULL, 1072),
    ('r25t73', 'Tax Assessment Report', NULL, 'M23', 'view', 'hr.v_tax_assessment', 'income_tax', 'fy_off', false, NULL, 1073),
    ('r25t74', 'Statement of PF', NULL, 'M16', 'view', 'hr.v_pf_statement', 'provident_fund', 'employee', false, NULL, 1074),
    ('r25t75', 'Employee Wise PF Product & Profit Details', NULL, 'M16', 'view', 'hr.v_pf_product_profit', 'provident_fund', 'emp_fy', false, NULL, 1075),
    ('r25t76', 'PF Product & Profit Summery Report', NULL, 'M16', 'view', 'hr.v_pf_product_profit_summary', 'provident_fund', 'fy', false, NULL, 1076),
    ('r25t77', 'Date Wise PF Payment List', NULL, 'M16', 'view', 'hr.v_pf_payments', 'provident_fund', 'range', false, NULL, 1077),
    ('r25t78', 'Employee Wise Risk & Charge', NULL, 'M25', 'view', 'hr.v_risk_charge', 'payroll_runs', 'month_off', false, NULL, 1078),
    ('r25t79', 'Grade Wise(DGM/AGM/SPO/PO/SO etc.) Employee List', NULL, 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 1079),
    ('r25t80', 'Zone Wise Employee List', NULL, 'M01', 'view', 'hr.v_employee_lists', 'employee_records', 'office', false, NULL, 1080),
    ('r25t81', 'Fiscal year wise list of Employee who participated in Training', NULL, 'M11', 'function', 'hr.fy_training_participants(smallint)', 'training', 'fy', false, NULL, 1081)
)
INSERT INTO hr.report_catalogue (report_code, name_en, spec_ref, module_code, source_kind, source_object,
                                 resource_code, parameters, output_formats, is_document, sort_order)
SELECT r.report_code,
       r.name_en,
       coalesce(r.spec_ref, '25.t: ' || r.name_en),
       r.module_code,
       r.source_kind,
       r.source_object,
       r.resource_code,
       p.j,
       coalesce(r.formats::text[], '{screen,pdf,xlsx,docx,html}'::text[]),
       r.is_document,
       r.sort_order::smallint
  FROM r
  JOIN p ON p.k = r.pk
ON CONFLICT (report_code) DO NOTHING;

-- =====================================================================================
-- Ad-hoc datasets and their columns
-- =====================================================================================

INSERT INTO hr.adhoc_datasets (dataset_code, name_en, view_name, resource_code)
VALUES
  ('employees',           'Employees',              'v_employee_list',            'employee_records'),
  ('postings',            'Postings',               'v_tenure_sheet',             'employee_records'),
  ('leave_applications',  'Leave applications',     'v_leave_applications',       'leave'),
  ('attendance_days',     'Attendance days',        'v_daily_attendance',         'attendance'),
  ('pay_run_employees',   'Pay run employees',      'v_salary_statement',         'payroll_runs'),
  ('pf_statement',        'PF statement',           'v_pf_statement',             'provident_fund'),
  ('loans_balance',       'Loans balance',          'v_loan_balance_statement',   'loans'),
  ('training_participants', 'Training participants', 'v_employee_training_status', 'training'),
  ('acr_status',          'ACR status',             'v_acr_status',               'acr'),
  ('audit_observations',  'Audit observations',     'v_internal_audit_register',  'audit_observations')
ON CONFLICT (dataset_code) DO NOTHING;

INSERT INTO hr.adhoc_dataset_columns (dataset_id, column_name, label_en, data_type)
SELECT d.id, c.column_name, c.label_en, c.data_type
  FROM (VALUES
    -- employees
    ('employees', 'employee_no',            'Employee No.',          'text'),
    ('employees', 'personal_file_no',       'Personal File No.',     'text'),
    ('employees', 'name_en',                'Name',                  'text'),
    ('employees', 'name_bn',                'Name (Bengali)',        'text'),
    ('employees', 'designation_short_name', 'Designation',           'text'),
    ('employees', 'post_name_en',           'Post',                  'text'),
    ('employees', 'office_name_en',         'Office',                'text'),
    ('employees', 'division_name_en',       'Division',              'text'),
    ('employees', 'status_name_en',         'Status',                'text'),
    ('employees', 'class_name_en',          'Class',                 'text'),
    ('employees', 'joining_date',           'Joining date',          'date'),
    ('employees', 'prl_start_date',         'PRL start date',        'date'),
    -- postings
    ('postings', 'employee_no',             'Employee No.',          'text'),
    ('postings', 'name_en',                 'Name',                  'text'),
    ('postings', 'office_name_en',          'Office',                'text'),
    ('postings', 'designation_name_en',     'Designation',           'text'),
    ('postings', 'post_name_en',            'Post',                  'text'),
    ('postings', 'appointment_nature',      'Nature',                'text'),
    ('postings', 'source',                  'Source',                'text'),
    ('postings', 'order_no',                'Order No.',             'text'),
    ('postings', 'effective_from',          'From',                  'date'),
    ('postings', 'effective_to',            'To',                    'date'),
    ('postings', 'duration_days',           'Duration (days)',       'integer'),
    ('postings', 'duration_text',           'Duration',              'text'),
    -- leave applications
    ('leave_applications', 'employee_no',        'Employee No.',     'text'),
    ('leave_applications', 'employee_name_en',   'Name',             'text'),
    ('leave_applications', 'leave_code',         'Leave code',       'text'),
    ('leave_applications', 'leave_type_name_en', 'Leave type',       'text'),
    ('leave_applications', 'from_date',          'From',             'date'),
    ('leave_applications', 'to_date',            'To',               'date'),
    ('leave_applications', 'days_x100',          'Days x100',        'integer'),
    ('leave_applications', 'status',             'Status',           'text'),
    ('leave_applications', 'rejoined_on',        'Rejoined on',      'date'),
    ('leave_applications', 'approved_by_name',   'Approved by',      'text'),
    -- attendance days
    ('attendance_days', 'att_date',           'Date',                'date'),
    ('attendance_days', 'employee_no',        'Employee No.',        'text'),
    ('attendance_days', 'employee_name_en',   'Name',                'text'),
    ('attendance_days', 'office_name_en',     'Office',              'text'),
    ('attendance_days', 'day_status',         'Day status',          'text'),
    ('attendance_days', 'late_minutes',       'Late (minutes)',      'integer'),
    ('attendance_days', 'early_exit_minutes', 'Early exit (minutes)', 'integer'),
    ('attendance_days', 'overtime_minutes',   'Overtime (minutes)',  'integer'),
    -- pay run employees (step 22 view)
    ('pay_run_employees', 'run_no',           'Run No.',             'text'),
    ('pay_run_employees', 'period_key',       'Period',              'text'),
    ('pay_run_employees', 'name_en',          'Name',                'text'),
    ('pay_run_employees', 'designation',      'Designation',         'text'),
    ('pay_run_employees', 'office_name',      'Office',              'text'),
    ('pay_run_employees', 'net_poisha',       'Net pay',             'money'),
    ('pay_run_employees', 'held',             'Held',                'boolean'),
    ('pay_run_employees', 'comments',         'Comments',            'text'),
    -- PF statement
    ('pf_statement', 'index_no',              'PF index No.',        'text'),
    ('pf_statement', 'employee_name',         'Name',                'text'),
    ('pf_statement', 'status',                'Status',              'text'),
    ('pf_statement', 'balance_poisha',        'Balance',             'money'),
    ('pf_statement', 'available_poisha',      'Available',           'money'),
    ('pf_statement', 'open_advance_poisha',   'Open advance',        'money'),
    ('pf_statement', 'last_interest_date',    'Last interest date',  'date'),
    ('pf_statement', 'last_interest_poisha',  'Last interest',       'money'),
    -- loans balance
    ('loans_balance', 'loan_no',                    'Loan No.',              'text'),
    ('loans_balance', 'employee_no',                'Employee No.',          'text'),
    ('loans_balance', 'employee_name',              'Name',                  'text'),
    ('loans_balance', 'loan_type',                  'Loan type',             'text'),
    ('loans_balance', 'sanctioned_amount_poisha',   'Sanctioned',            'money'),
    ('loans_balance', 'disbursed_on',               'Disbursed on',          'date'),
    ('loans_balance', 'installments',               'Installments',          'integer'),
    ('loans_balance', 'installments_paid',          'Installments paid',     'integer'),
    ('loans_balance', 'installments_remaining',     'Installments remaining', 'integer'),
    ('loans_balance', 'principal_recovered_poisha', 'Principal recovered',   'money'),
    ('loans_balance', 'interest_charged_poisha',    'Interest charged',      'money'),
    ('loans_balance', 'outstanding_poisha',         'Outstanding',           'money'),
    ('loans_balance', 'last_installment_month',     'Last installment month', 'date'),
    ('loans_balance', 'status',                     'Status',                'text'),
    -- training participants
    ('training_participants', 'employee_no',         'Employee No.',   'text'),
    ('training_participants', 'name_en',             'Name',           'text'),
    ('training_participants', 'designation_name_en', 'Designation',    'text'),
    ('training_participants', 'office_name_en',      'Office',         'text'),
    ('training_participants', 'course_title_en',     'Course',         'text'),
    ('training_participants', 'batch_code',          'Batch',          'text'),
    ('training_participants', 'institute_name_en',   'Institute',      'text'),
    ('training_participants', 'delivery',            'Delivery',       'text'),
    ('training_participants', 'start_date',          'Start',          'date'),
    ('training_participants', 'end_date',            'End',            'date'),
    ('training_participants', 'nomination_status',   'Status',         'text'),
    ('training_participants', 'completed_on',        'Completed on',   'date'),
    ('training_participants', 'certificate_no',      'Certificate No.', 'text'),
    -- ACR status
    ('acr_status', 'employee_no',           'Employee No.',          'text'),
    ('acr_status', 'employee_name_en',      'Name',                  'text'),
    ('acr_status', 'acr_year',              'Year',                  'integer'),
    ('acr_status', 'period_from',           'Period from',           'date'),
    ('acr_status', 'period_to',             'Period to',             'date'),
    ('acr_status', 'category',              'Category',              'text'),
    ('acr_status', 'rater_name_en',         'Rater',                 'text'),
    ('acr_status', 'countersigner_name_en', 'Countersigner',         'text'),
    ('acr_status', 'status',                'Status',                'text'),
    ('acr_status', 'due_date',              'Due date',              'date'),
    ('acr_status', 'days_overdue',          'Days overdue',          'integer'),
    ('acr_status', 'total_score_x100',      'Score x100',            'integer'),
    ('acr_status', 'band_code',             'Band',                  'text'),
    -- audit observations (step 17 view)
    ('audit_observations', 'audit_no',                      'Audit No.',                  'text'),
    ('audit_observations', 'office_name_en',                'Branch/Office',              'text'),
    ('audit_observations', 'period_from',                   'Period from',                'date'),
    ('audit_observations', 'period_to',                     'Period to',                  'date'),
    ('audit_observations', 'para_no',                       'Para No.',                   'text'),
    ('audit_observations', 'title',                         'Title',                      'text'),
    ('audit_observations', 'description',                   'Description',                'text'),
    ('audit_observations', 'branch_answer',                 'Branch answer',              'text'),
    ('audit_observations', 'controlling_authority_comment', 'Controlling authority comment', 'text'),
    ('audit_observations', 'division_ho_comment',           'Division / HO comment',      'text')
  ) AS c (dataset_code, column_name, label_en, data_type)
  JOIN hr.adhoc_datasets d ON d.dataset_code = c.dataset_code
ON CONFLICT (dataset_id, column_name) DO NOTHING;

COMMIT;
