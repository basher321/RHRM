# 33 - Employee APIs (Annex-II M01)

Purpose
Expose the employee record from database steps 05-06 - search, full record with
field-level rules, create and edit, dated name and address changes, background lists,
quotas, documents with secure file storage, encrypted NID / E-TIN entry and logged
reveal, read-only history, drop-down lookups, and the employee's own view.

Scope
Exactly these files:
1. db/migrations/026_employee_api_support.sql - Contract A; ends with
   SELECT hr.assert_rls_conventions().
2. db/tests/t219..t220.
3. backend/app/files.py (file store), backend/app/fields.py (field rule helper).
4. backend/app/routers/employees.py, employee_background.py, documents.py, lookups.py,
   me_employee.py; matching services and schemas.
5. Changes to backend/app/config.py (RAKUB_FILE_STORE_DIR, max upload 10 MB),
   backend/.env.example, backend/app/main.py.
6. backend/tests/test_b35 ... test_b48.
No legacy data load, no appointment / transfer / promotion APIs (step 34).

Contract

A. Database support (migration 026)
  hr.field_access_map(p_resource_code TEXT) RETURNS TABLE (field_name TEXT, access TEXT,
  is_required BOOLEAN) - for hr.current_user_id(): every field that has a field rule
  for any of the user's current roles, with the most open access and is_required true
  if any 'edit' rule requires it; STABLE; EXECUTE to rakub_app.
  hr.change_employee_name(p_employee_id uuid, p_effective_from DATE, p_row jsonb)
  RETURNS uuid and hr.change_employee_address(p_employee_id uuid, p_kind TEXT,
  p_effective_from DATE, p_row jsonb) RETURNS uuid - close the row valid on
  p_effective_from (effective_to = p_effective_from - 1) and insert the new one in one
  call; p_effective_from must be after the current row's effective_from; SECURITY
  INVOKER (RLS and permissions apply).
  SQL tests:
  t219_field_map     a role with nid_enc hidden and mobile required returns those two
                     rows; a user with two roles gets the more open access.
  t220_dated_change  change_employee_name closes the old row the day before and adds the
                     new one; a date not after the current start fails.

B. Employee record (routers/employees.py; resource employee_records)
  GET /employees - Step 32 list pattern over hr.v_employee_list. Filters: office (with
  f.office_tree.eq=<office_id> meaning that office and all below it), designation, post,
  status, class, gender, blood_group, home_district, joining_date, date_of_birth,
  prl_start_date (ranges allowed), is_sample. Keyword over name_en, name_bn,
  employee_no, personal_file_no, nid_last4.
  GET /employees/{id} - one JSON document: core fields; current name row; current
  addresses by kind; current posting (office, department, designation with grade, post,
  nature), status and class; quotas; PRL and retirement dates; nid_last4 and etin_last4
  (never full numbers); photo and signature document ids; plus "field_meta":
  {field: {access, required}} from hr.field_access_map. Fields with access 'hidden' are
  removed from the response. "version" for the core row.
  POST /employees (employee_records 'create') - core fields (employee_no, file_post_code,
  date_of_birth, dob_source, dob_as_per_nid, gender, religion_id, blood_group,
  marital_status, marriage_date, home_district_id, nationality, email, mobile,
  emergency_mobile, languages, joining_date, appointed_office_id, confirmation_date)
  plus the first name row and the permanent and mailing addresses, all in one
  transaction. Fields required by field_meta must be present (422 'required_field').
  Postings, status and class are not accepted here.
  PATCH /employees/{id} (employee_records 'edit') - only allow-listed core fields; any
  field whose access is 'hidden' or 'read' for the user is rejected with 403
  'field_not_editable' naming the field; version check.
  POST /employees/{id}/name-changes {effective_from, name fields...} ->
  hr.change_employee_name. POST /employees/{id}/address-changes {kind, effective_from,
  address fields} -> hr.change_employee_address.
  GET /employees/{id}/names, /addresses (full history).

C. Quotas
  GET /employees/{id}/quotas, POST {quota_type_id, certificate_no},
  PATCH /employee-quotas/{id} {certificate_no, version}.

D. Background (routers/employee_background.py)
  For each of education, banking-diplomas, professional-degrees, computer-courses,
  prior-experience, siblings: GET /employees/{id}/<kind>, POST /employees/{id}/<kind>,
  PATCH /employee-<kind>/{row_id} (version check). Database rules (GPA, board, passing
  year, experience before joining, etc.) come back as 422 with the database message.
  GET /employees/{id}/highest-education.

E. Documents (routers/documents.py, files.py)
  POST /employees/{id}/documents (multipart: file, doc_kind, title) - employee_records
  'edit' on that employee. files.py: read up to 10 MB + 1 byte (reject above 10 MB with
  413); detect type from the first bytes (%PDF -> application/pdf, FF D8 FF ->
  image/jpeg, 89 50 4E 47 -> image/png; anything else 415); compute sha256; store at
  <RAKUB_FILE_STORE_DIR>/<first 2 hex>/<next 2 hex>/<sha256> if not already there
  (write to a temp file then rename); insert hr.documents with storage_key =
  the relative path. File names are kept only as metadata (sanitised).
  GET /employees/{id}/documents (list pattern), GET /documents/{doc_id} (metadata),
  GET /documents/{doc_id}/content - the row must be visible to the user (RLS) or 404;
  streams the file with Content-Type from the row, Content-Disposition attachment with
  the sanitised file name, X-Content-Type-Options nosniff, Cache-Control no-store.
  PATCH /documents/{doc_id} {title, is_active, version}.
  PUT /employees/{id}/photo {document_id} and PUT /employees/{id}/signature
  {document_id} - the document must belong to the employee and be of kind photo /
  signature.
  The file store directory must be outside the project and the web root; startup fails
  with a clear message when it is missing or not writable.

F. NID and E-TIN (encrypted)
  PUT /employees/{id}/nid {value} and PUT /employees/{id}/etin {value} - run in a
  transaction with need_enc_key=True and call hr.set_employee_secret; the value is never
  logged; the response returns only the last 4 characters.
  POST /employees/{id}/reveal {field: 'nid'|'etin'} - need_enc_key=True,
  hr.reveal_employee_secret (permission check and reveal log in the database); response
  {field, value} with Cache-Control no-store; 403 'not_permitted' otherwise.

G. History (read-only)
  GET /employees/{id}/postings, /status-history, /class-history, /service-book
  (hr.service_book; disciplinary rows appear only when the database allows),
  /pay-history (hr.v_pay_fixation_sheet rows for that employee, only with
  pay_fixation 'view').

H. Lookups (routers/lookups.py; any signed-in user)
  GET /lookups/{name} for: designations (with grade), posts (with allowed levels),
  employee_classes, employment_statuses, quota_types, religions, geo_divisions,
  geo_districts (?division), geo_thanas (?district), exam_levels, education_boards,
  offices (?level, ?parent, active only, limited to the user's scope unless
  ?all=true and has_all_offices), departments (?office). Each returns
  [{id, code, name_en, name_bn, extra...}] for active rows, sorted by sort_order.
  Responses may be cached by the browser for 5 minutes (Cache-Control private,
  max-age=300).

I. Self-service (routers/me_employee.py)
  GET /me/employee - the record of hr.current_employee_id() in the same shape as B
  (404 'no_linked_employee' when none); GET /me/employee/<kind> for background lists,
  /me/employee/documents, /me/employee/service-book. Read-only.

J. Backend tests
  test_b35_list_search    keyword with a Bengali name, wildcard on employee_no,
                          office_tree filter, joining_date between - correct rows.
  test_b36_list_scope     a zone user lists only the zone's employees.
  test_b37_record_meta    the record includes field_meta; a branch_manager does not get
                          nid_last4 when nid_enc is hidden for that role.
  test_b38_create         create with names and two addresses in one call; a missing
                          required field gives 422 required_field; a DOB after joining
                          gives the database message.
  test_b39_patch_fields   patching a 'read' field gives 403 field_not_editable; a stale
                          version gives 409.
  test_b40_dated_changes  a name change and an address change close the old rows the day
                          before.
  test_b41_background     add education (GPA) and prior experience; invalid GPA and
                          experience after joining give 422 with database messages.
  test_b42_upload_ok      a small PDF uploads, is stored once even if uploaded twice
                          (same storage_key), and downloads with the right headers.
  test_b43_upload_bad     a .pdf name with PNG bytes is stored as image/png or refused by
                          kind rule; a text file gives 415; 10 MB + 1 byte gives 413.
  test_b44_doc_access     a user who cannot see the employee gets 404 for the document
                          content.
  test_b45_nid            setting an NID returns last 4 only; reveal works for HR and is
                          logged; reveal by branch_manager gives 403; the value never
                          appears in the captured log output.
  test_b46_history        postings, status history and service book come back in date
                          order; pay history needs pay_fixation view.
  test_b47_lookups        designations lookup returns active rows with grade; offices
                          lookup is limited to the user's scope.
  test_b48_self_service   an employee_self_service user gets /me/employee and own
                          documents, gets 403 or 404 for another employee, and cannot
                          PATCH their own record.

Functional rules
- Field rules decide what each user sees and edits; hidden fields never leave the server.
- Full NID / E-TIN values exist only in the reveal response and are never logged.
- Files are checked by content, stored once, never served inline, and only to users who
  can see the record.
- Postings, status and class change only through service events.

Non-functional rules
- GET /employees page of 25 over 5,000 employees in under 300 ms; GET /employees/{id}
  in under 300 ms; a 5 MB upload in under 2 s.

Acceptance criteria
- db/tools/run_tests.ps1 passes t01 to t220.
- backend/tools/test.ps1 passes b01 to b48; ruff check passes.

Assumptions
- Steps 30-32 are done. RAKUB_FILE_STORE_DIR points to a folder outside the project
  that is included in the server backup. Virus scanning of uploads, if RAKUB requires
  it, is added at deployment.
