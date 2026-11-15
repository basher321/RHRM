-- t203_spec_reports: the catalogue has exactly one row for each report named in item 25
-- of the source specification: 25.a to 25.s (spec_ref '25.a' ... '25.s') and every name
-- in the 25.t "Others Reports" list (spec_ref '25.t: <name>'). The expected list below
-- is copied from the source (original copy, 81 names in 25.t). Two names contain an en
-- dash (U+2013), written as U&'\2013' so this file stays plain ASCII. The test lists
-- every expected spec_ref that is missing or appears more than once.
-- Needs the seed db/seed/023_reports.sql.
\set ON_ERROR_STOP 1
BEGIN;
SET LOCAL app.client_ip  = '127.0.0.1';
SET LOCAL app.request_id = 't203_spec_reports';

DO $$
DECLARE
  v_sa       uuid;
  v_expected text[];
  v_bad      text;
  v_count    integer;
  v_state    text;
  v_msg      text;
BEGIN
  SELECT user_id INTO v_sa FROM hr.get_login_user('superadmin');
  IF v_sa IS NULL THEN
    RAISE EXCEPTION 't203_spec_reports failed: superadmin not found (run migrate.ps1 -Seed)';
  END IF;
  PERFORM set_config('app.user_id', v_sa::text, true);

  v_expected := ARRAY[
    '25.a', '25.b', '25.c', '25.d', '25.e', '25.f', '25.g', '25.h', '25.i', '25.j',
    '25.k', '25.l', '25.m', '25.n', '25.o', '25.p', '25.q', '25.r', '25.s',
    '25.t: Employee Master Full Details',
    '25.t: Employee Service Record',
    '25.t: Employee Personal info & Service Record',
    '25.t: Male/Female Employee List',
    '25.t: Blood Group Wise Employee List',
    '25.t: Status wise Employee list',
    '25.t: Division Wise Employee List',
    '25.t: Dist. Zone Wise Employee List',
    '25.t: Employee Job Duration In Present Place',
    '25.t: Employee Job Duration In Same Position',
    '25.t: Branch Wise Employee List',
    '25.t: Geographical Employee List',
    '25.t: Joining Employee List (Particular Date Range)',
    '25.t: Employee Job Duration in Same Division',
    '25.t: Experience Certificate',
    '25.t: Month Wise Confirmation Due List',
    '25.t: Active Employee List',
    '25.t: Employee List As On Date',
    '25.t: Year wise resigned EMP List',
    '25.t: Employee Wise No. of Increment Report',
    '25.t: Interview Call For Conf. / Promotion',
    '25.t: Conf./Promotion Interview Report (Excel)',
    '25.t: Type Wise PR/IN/CF/Others Entry Report',
    '25.t: Basic Pay Fixation Sheet',
    '25.t: Due Increment Employee List',
    '25.t: Letter of NP/IN/PR',
    '25.t: Initial/Current Basic And Increment Amount',
    '25.t: Basic And Initial Basic of NPS',
    '25.t: Comparison Before NPS Process',
    '25.t: Status Wise Transfer History',
    '25.t: Employee Wise Leave Application',
    '25.t: Employee Wise Leave Balance Report',
    '25.t: Leave History Report(Without/With Pay)',
    '25.t: Leave Balance Report',
    '25.t: Month Wise Privilege Report',
    '25.t: Online APA Form',
    '25.t: Annual Confidential Report(ACR)',
    '25.t: ACR Evaluation Report',
    '25.t: ACR Report(Without Rating )',
    '25.t: ACR Not Fill Up Employee List',
    '25.t: ACR Evaluation Due Report',
    '25.t: ACR Request Enquiry Form',
    '25.t: ACR Status Enquiry & Run Report',
    '25.t: Employee Details Like ACR Front page',
    '25.t: Organogram wise Head Office & Branch Standard Manpower',
    '25.t: Daily Attendance Single Employee',
    '25.t: Monthly Attendance Multiple Employees',
    '25.t: Multiple Log Entry',
    '25.t: Employee Attendance Monthly',
    '25.t: Late & Absent Employee List',
    '25.t: Date Range Wise Summery Attendance Report',
    U&'25.t: Daily/Date Range wise Early Exit \2013 Single Employee',
    U&'25.t: Daily/Date Range wise Early Exit \2013 Division/Dept./Function',
    '25.t: Employee wise Training Statement',
    '25.t: Course Name Wise Training',
    '25.t: Employee Ageing Report',
    '25.t: Current Manpower Position Employee Wise',
    '25.t: Year Wise Employee Growth',
    '25.t: Employee Wise Duration at Current Designation',
    '25.t: Increment/Promotion Year Wise',
    '25.t: Employment History',
    '25.t: Designation Wise Summery of Employee',
    '25.t: Year Wise Employee Retirement List',
    '25.t: Gratuity Provision List',
    '25.t: Functional Grade wise Manpower (Branch)',
    '25.t: Functional Grade wise Manpower (H.O)',
    '25.t: Employee Leave Encashment Report',
    '25.t: Travelling Bill Report',
    '25.t: Employee LFA List',
    '25.t: Employee Bonus List',
    '25.t: Yearly Tax Certificate Report',
    '25.t: Month Wise Employee Tax History',
    '25.t: Tax Assessment Report',
    '25.t: Statement of PF',
    '25.t: Employee Wise PF Product & Profit Details',
    '25.t: PF Product & Profit Summery Report',
    '25.t: Date Wise PF Payment List',
    '25.t: Employee Wise Risk & Charge',
    '25.t: Grade Wise(DGM/AGM/SPO/PO/SO etc.) Employee List',
    '25.t: Zone Wise Employee List',
    '25.t: Fiscal year wise list of Employee who participated in Training'
  ];
  IF cardinality(v_expected) <> 100 THEN
    RAISE EXCEPTION 't203_spec_reports failed: the expected list has % entries, expected 100 (19 + 81)',
      cardinality(v_expected);
  END IF;

  SELECT count(*), string_agg(format('[%s] x%s', x.ref, x.n), '; ' ORDER BY x.ord)
    INTO v_count, v_bad
    FROM (SELECT e.ref, e.ord, (SELECT count(*) FROM hr.report_catalogue c WHERE c.spec_ref = e.ref) AS n
            FROM unnest(v_expected) WITH ORDINALITY AS e (ref, ord)) x
   WHERE x.n <> 1;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 't203_spec_reports failed: % spec reference(s) without exactly one catalogue row: %', v_count, v_bad;
  END IF;
EXCEPTION WHEN OTHERS THEN
  GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE, v_msg = MESSAGE_TEXT;
  IF v_msg LIKE 't203_spec_reports failed:%' THEN RAISE; END IF;
  RAISE EXCEPTION 't203_spec_reports failed: unexpected error %: %', v_state, v_msg;
END
$$;

ROLLBACK;
\echo OK t203_spec_reports
