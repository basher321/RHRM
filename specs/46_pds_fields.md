# Step 46: Personal Data Sheet (PDS) fields and document

Written by Claude from the user's request of 2026-12-04 ("option B"): every field of the
old system's Personal Data Sheet (`D:\RHRM Document\101279_pds.pdf`) is stored, loaded
from the old database dump, and printed from Employee 360 in the same layout.

## Scope

1. Migration `045_pds_fields.sql`:
   - `hr.employee_pds_details` (one row per employee): birth place, passport, birth
     certificate, hobby, extra-curricular, parents' and office contacts, police
     verification, benevolent no., joining designation and scale, employment category
     (General/ICT/Engineering), last promotion date, promotion date as officer, PF type and
     subscription rate as recorded, present scale and basic pay (poisha) as recorded, date of
     last increment, field experience (years), surety (name, address, amount in poisha),
     cash security account (encrypted), study permission (authority, letter ref., date,
     course), JAIBB / DAIBB as recorded (diploma, enrolment, roll, year, month).
   - `hr.employee_spouses`, `hr.employee_children` (NID encrypted).
   - `hr.legacy_career_records`: the old system's transfer, promotion, reward, punishment
     and lien rows as recorded (from/to, as, dates, reference numbers, authority). Read-only
     history for the PDS; the service book (`hr.service_book_legacy`) is unchanged.
   - New columns: `employee_addresses` village, house_no, road_block, union_ward;
     `employee_education` duration_years, session_text, exam_roll;
     `employee_external_trainings` title_text, evaluation_text.
   - `hr.reveal_pds_secret(kind, id)`: spouse / child NID, cash security account and salary
     account, with the same permission check and reveal log as the employee's NID.
2. Legacy import (spec 45) also fills the above. A value the old data does not hold stays
   empty; nothing is made up.
3. `GET /api/v1/employees/{id}/pds`: every PDS field of one employee. Encrypted values are
   shown in full only when the user may see the employee's NID and the key is set;
   otherwise the last 4 digits.
4. Employee 360: a "Personal Data Sheet" button opens the printable PDS (4 parts, same
   order and labels as the old sheet). Fields with no value print empty.

Not in scope: edit screens for the new fields (the import loads them); photos and
signatures from the old system (the dump holds file paths only).

## Tests

`db/tests/t240_pds_fields.sql`, `backend/tests/test_b452_pds.py`.

## Employees loaded before this step (2026-12-04)

The 3,582 employees were imported before migration 045. A new run of the import (command
or Settings > Data Upload) now adds, for an employee already present, only what is still
missing: PDS details, spouses, children, old career rows, the new address / education /
training columns, and NID / E-TIN / salary account / spouse and child NID / cash security
account when RAKUB_ENC_KEY is set. Values already stored are never changed.
Dry run on the real dump: PDS details 3,582, spouses 2,974, children 4,020, career rows
19,665 (old punishment table is empty), address parts 7,071, education 12,765, training 5,433.
