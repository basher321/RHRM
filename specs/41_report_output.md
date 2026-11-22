# 41 - Report output, letters, bank file and ad-hoc reports (Annex-I reporting,
#      printing and search; item 25 reports)

Purpose
Turn every catalogued report and every letter into screen, PDF, Excel, Word or HTML
output with the date / time / operator stamp, run file outputs concurrently in the
background, e-mail them to allowed addresses, produce the bank salary file, and expose
the ad-hoc report builder.

Scope
Exactly these files:
1. db/migrations/030_report_output.sql - Contract A; ends with
   SELECT hr.assert_rls_conventions().
2. db/seed/030_report_settings.sql - the parameters in A. Safe to run twice.
3. db/tests/t227.
4. backend/app/reporting/__init__.py, runner.py, render_pdf.py, render_xlsx.py,
   render_docx.py, render_html.py, stamp.py, mailer.py, bank_file.py, letters.py.
5. backend/app/report_templates/ (base.html with letterhead, stamp and page numbers;
   table.html for tabular reports; one HTML template per letter in G) and
   backend/app/fonts/NotoSansBengali-Regular.ttf, NotoSansBengali-Bold.ttf (with the
   font's licence file).
6. backend/app/routers/reports.py, adhoc.py, letters.py; schemas.
7. Changes to config.py (SMTP settings, report worker count), main.py, pyproject.toml
   (playwright, openpyxl, python-docx, jinja2), .env.example, README.md (how to install
   the Chromium browser for Playwright once).
8. backend/tests/test_b137 ... test_b150.
No frontend.

Contract

A. Database (migration 030)
  ALTER hr.report_runs ADD status TEXT NOT NULL DEFAULT 'done' CHECK (status IN
  ('queued','running','done','failed')), ADD error_text TEXT NULL, ADD storage_key
  TEXT NULL, ADD mime_type TEXT NULL, ADD size_bytes BIGINT NULL, ADD finished_at
  timestamptz NULL, ADD expires_at timestamptz NULL, ADD template_code TEXT NULL,
  ADD record_id uuid NULL; extend output_format with 'csv'. The step 23 "rows never
  change" trigger is changed to allow only these columns to change, and only from
  queued -> running -> done / failed.
  CHECK (num_nonnulls(report_code, saved_report_id, template_code) = 1).
  ALTER hr.report_catalogue ADD column_labels jsonb NOT NULL DEFAULT '{}'
  ({"column_name": {"en": "...", "bn": "..."}}).
  hr.letter_templates: template_code TEXT UNIQUE, name_en TEXT NOT NULL,
  source_kind ('view' | 'function'), source_object TEXT NOT NULL (returns one row for
  a record_id), resource_code TEXT NOT NULL, is_active. Seed the codes in G.
  Parameters (system, effective 2000-01-01; placeholders to CONFIRM WITH RAKUB):
  org_name_en 'Rajshahi Krishi Unnayan Bank', org_name_bn (Bengali name),
  org_address_en 'Head Office, Rajshahi' , org_logo_storage_key '' (empty = no logo),
  report_email_domains 'rakub.org.bd', report_file_retention_days 7,
  report_max_rows_file 200000, report_max_concurrent 4.
  SQL test:
  t227_report_runs  a queued run can move to running and done with file columns; any
                    other column change and a done -> running change fail; the
                    num_nonnulls check holds.

B. Running catalogued reports (reports.py, reporting/runner.py)
  GET /reports/catalogue - active catalogue rows the user may run
  (hr.can_run_report), grouped by module, with parameters.
  GET /reports/{report_code} - definition and parameter schema.
  POST /reports/{report_code}/run {params, format, email_to?}:
   - validates params against the catalogue's parameter list (types: date, date_range,
     office, fiscal_year, month, employee, text);
   - format 'screen': runs the source in the request transaction with the user's
     context and returns {columns (with labels), rows, page, total} using the Step 32
     paging (no stamp needed on screen; the run is still logged with
     hr.log_report_run);
   - formats pdf, xlsx, docx, html, csv: logs a run with status 'queued' and returns
     202 {run_id}; the background runner (D) produces the file.
  GET /report-runs/{id} (status, error, size, expires_at; own runs or audit_trail view),
  GET /report-runs/{id}/file (done runs only; own runs; streams with
  Content-Disposition attachment, Cache-Control no-store; 410 after expires_at),
  GET /report-runs (own history).

C. Rendering and stamp (render_*.py, stamp.py)
  Every file output carries: letterhead (org name in English and Bengali, address,
  logo when set), report title, the parameters used, and on every page or sheet the
  stamp 'Printed by <username> (<display name>) on DD-Mon-YYYY HH:MM, Run <run no>,
  Page x of y' in Asia/Dhaka time from hr.log_report_run.
  PDF: Jinja2 HTML -> headless Chromium (Playwright) page.pdf, A4, header / footer
  templates for the stamp and page numbers, bundled Noto Sans Bengali (no internet),
  landscape when a table has more than 8 columns.
  XLSX: openpyxl, title rows, bold header, frozen header row, money columns as numbers in
  taka with 2 decimals (converted from poisha exactly), the stamp in the sheet header /
  footer and in a final row.
  DOCX: python-docx, title, table with header row, stamp in the footer with page number
  fields.
  HTML: the same template as PDF, self-contained (fonts embedded as data URLs), stamp at
  top and bottom.
  CSV: UTF-8 with BOM (so Excel shows Bengali correctly), stamp in the first line.
  Money columns (names ending _poisha) are shown in taka with thousands separators in
  the Bangladesh style (12,34,567.00) in PDF / HTML / DOCX.
  Columns ending _enc or _hash are never rendered.

D. Concurrency (runner.py)
  An in-process runner with an asyncio semaphore of report_max_concurrent. Each job:
  marks the run 'running', opens its own transaction with the requesting user's
  context (user_id, request id of the job) so RLS applies exactly as for that user,
  fetches at most report_max_rows_file rows (more -> failed with a clear message),
  renders, writes the file to <RAKUB_FILE_STORE_DIR>/reports/<yyyy>/<mm>/<run id>.<ext>,
  marks 'done' with size, mime type and expires_at (now + retention days), and e-mails
  when email_to was given. Errors mark 'failed' with a short error text (no SQL).
  On startup, runs left 'queued' or 'running' for more than 30 minutes are marked
  'failed' with 'interrupted'.

E. E-mail (mailer.py)
  Settings RAKUB_SMTP_HOST, PORT, USER, PASSWORD (secret), FROM, USE_TLS. If the host
  is not set, e-mail requests return 503 'email_not_configured'. Recipients must be a
  registered app user's e-mail or end with one of report_email_domains; others -> 422
  'recipient_not_allowed'. The file is attached (max 15 MB; larger -> the e-mail carries
  a note to download from the system instead). POST /report-runs/{id}/email {to[],
  subject?, message?} for a done run.

F. Ad-hoc builder (adhoc.py) - the wizard's API
  GET /adhoc/datasets (those the user may use), GET /adhoc/datasets/{code}/columns,
  POST /adhoc/preview {dataset_code, definition} -> hr.run_adhoc_report with page size 50,
  POST /adhoc/run {dataset_code, definition, format} -> like B for files (the runner calls
  hr.run_adhoc_report with adhoc_max_rows), GET / POST / PATCH /adhoc/saved (own and
  shared), POST /adhoc/saved/{id}/run {format}.

G. Letters and certificates (letters.py, reporting/letters.py)
  Template codes and their sources (from earlier steps; each returns one row for a
  record id): appointment_letter (appointments), transfer_order and release_letter
  (transfer_orders), promotion_order (promotion_orders), prl_sanction (prl_sanctions),
  pf_final_grant (pf_final_settlements with payees), loan_sanction
  (hr.v_loan_sanction_letter), experience_certificate (employee + service book),
  pay_letter (pay_fixations: NP / IN / PR wording by kind), training_order (batch with
  confirmed nominees), training_release_letter and training_certificate
  (training_nominations), show_cause (show_causes), payslip (run employee),
  tax_certificate (employee + fiscal year).
  POST /letters/{template_code}/generate {record_id, format ('pdf' | 'docx'),
  fiscal_year? (tax_certificate only)} - the user must be able to see the record and
  hold 'view' on the template's resource; queued like B; the letter carries the
  letterhead and stamp.
  Shortcuts: GET /me/payslips/{run_id}/pdf and GET /me/tax/certificate/pdf?fiscal_year=
  (own records; generated synchronously, not stored).

H. Bank salary file (bank_file.py)
  POST /pay-runs/{id}/bank-file (payroll_runs 'approve'; finalised runs only;
  need_enc_key) - non-held employees with full account number, account name, amount
  (net, taka with 2 decimals), reference (run_no + employee_no); one CSV format defined in
  one function (BANK_FILE_COLUMNS); the run is logged (hr.log_report_run with
  output_format 'csv') and a hr.sensitive_reveals row is written; the file is stored
  like D and downloaded through /report-runs/{id}/file. Account numbers never appear in
  logs.

I. Backend tests
  test_b137_catalogue    the catalogue lists only reports the user may run; running an
                         unpermitted one gives 403.
  test_b138_screen       a screen run of the blood-group list returns rows with labels and
                         is logged in report_runs.
  test_b139_params       a wrong parameter type gives 422 naming the parameter.
  test_b140_pdf          a PDF run becomes 'done'; the file starts with %PDF; its text
                         contains the operator username, a Dhaka time and 'Page 1 of'.
  test_b141_bengali      a PDF of a report with a Bengali name contains that name as text
                         (extract with a PDF text library in the test).
  test_b142_xlsx_docx    XLSX has a frozen header, money as numbers with 2 decimals and the
                         stamp; DOCX has the stamp in the footer.
  test_b143_html_csv     HTML is self-contained (no external URLs); CSV starts with a BOM
                         and the stamp line.
  test_b144_concurrency  six runs queued together all finish; no more than
                         report_max_concurrent run at once (checked via timestamps).
  test_b145_rls_in_job   a zone user's background run contains only the zone's rows.
  test_b146_email        with a fake SMTP server in the test, an allowed recipient gets the
                         attachment; a disallowed domain gives 422; no SMTP host gives 503.
  test_b147_letters      transfer order and payslip letters render to PDF with the
                         letterhead and stamp; a user who cannot see the record gets 404.
  test_b148_bank_file    the bank file needs approve, includes full numbers in the file only,
                         excludes held employees, writes a sensitive_reveals row, and the
                         captured log has no account number.
  test_b149_adhoc        preview, save, share, run as XLSX; another user sees a shared saved
                         report but not a private one.
  test_b150_expiry       a run with expires_at in the past returns 410 on download.

Functional rules
- Every file output carries the letterhead and the date / time / operator stamp.
- Background jobs run with the requesting user's permissions and office scope.
- Sensitive columns are never rendered; full account numbers appear only in the bank
  file, which is approver-only and logged.
- Files are downloadable only by the user who ran them (or audit viewers) until they
  expire.

Non-functional rules
- A 5,000-row PDF in under 60 s; a 50,000-row XLSX in under 60 s; screen pages in under
  1 s.

Acceptance criteria
- db/tools/run_tests.ps1 passes t01 to t227.
- backend/tools/test.ps1 passes b01 to b150; ruff check passes.

Assumptions
- Steps 30-40 are done. Chromium for Playwright is installed once on the server
  (offline installer allowed). RAKUB confirms the letterhead, letter wording, e-mail
  domain, SMTP server and bank file format; each is a setting, template or one function.
