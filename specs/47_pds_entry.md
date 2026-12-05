# Step 47: Personal Data Sheet fields on the Employee Register and Profile

Written by Claude from the user's request of 2026-12-04 ("yes for all"): the PDS fields of
step 46 can be entered and changed on screens, for new employees and for employees
already in the system (including the imported ones).

## Scope

1. Migration `046_pds_entry.sql`:
   - `hr.change_employee_address` also takes the address parts village, house_no,
     road_block and union_ward.
   - `hr.set_pds_secret(kind, id, value)` (SECURITY INVOKER): stores a spouse NID, a child
     NID (10, 13 or 17 digits) or the cash security account encrypted with app.enc_key;
     returns the last 4.
2. API (resource `employee_records`):
   - `GET /api/v1/employees/{id}/pds-details` (view), `PUT .../pds-details` (edit; only the
     fields sent are written, null clears; the first save adds the row, which needs create).
   - `PUT /api/v1/employees/{id}/cash-security` (edit; encrypted; answer: last 4 only).
   - Profile lists `spouses` and `children` on the existing background pattern
     (`GET/POST /employees/{id}/spouses|children`, `PATCH /employee-spouses|employee-children/{id}`).
     `nid` in the body is stored encrypted; replies carry `nid_last4`, never the NID.
   - The address of an employee (create and address change) takes the address parts.
   - Education takes duration_years, session_text, exam_roll; the training history
     register (`train.hist`) takes title_text and evaluation_text.
   - The salary account uses the existing `POST /employees/{id}/bank-accounts` (needs edit
     on payroll_runs, as before).
3. New / Edit Employee Register: Personal (birth place, birth certificate, passport, hobby,
   extra curriculum), parents' contact numbers, Permanent and Present Address in parts
   (village/area, house, road/block/sector, post office, union/ward, police station,
   district), Service (employment status, PF type, police verification, benevolent no.),
   Office contact, Accounts (salary account and branch, cash security account), Surety
   (name, address, amount). The address line is built from the parts.
4. Employee Profile, tab "Experience & family": Spouse Information and Children
   Information lists. Qualifications: Session and Exam Roll. Training history: Title and
   Evaluation.

Not in scope: values the system works out or other screens record (promotion and
increment dates, present scale, PRL / retirement, JAIBB / DAIBB, study permission,
transfer / promotion / reward / punishment / lien records).

## Tests

`db/tests/t241_pds_entry.sql`, `backend/tests/test_b471_pds_entry.py`.
