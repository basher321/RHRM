# Step 45: Legacy HR data load (old system dump and PDS)

Written by Claude from the user's requests of 2026-12-04. Sources (read only, outside the repo):

- `D:\RHRM Document\id.sql`: MariaDB dump of RAKUB's old HR system (50 tables, 76 MB).
- `D:\RHRM Document\101279_pds.pdf`: the old system's 4-page Personal Data Sheet, printed
  from the same tables.

User decisions: "do not add or remove anything"; "do not make any data, set data as it
is now"; "do as you can with our current system with compatibility". So:

- No migration, no new columns, tables, screens or packages.
- Old values are loaded as they are into the existing tables, through the same rules,
  triggers, permissions and audit log as a screen entry.
- A value the old data does not hold is never made up: the row or field is written to a
  problem report instead. Old fields with no place in this system are listed, not stored.
- Nothing is deleted; sample data stays.

## Command

    python -m app.cli legacy-import --dump <id.sql> --out <folder> [--commit]

Dry run unless `--commit` (one transaction, rolled back). Runs as `rakub_app` with
`app.user_id` = superadmin. Writes `legacy_import_problems.csv` and
`legacy_unmapped_fields.csv` to `--out` (outside the repo: they hold personal data).
Employees whose `employee_no` exists are skipped, so a re-run adds only what is new.
NID / E-TIN / salary account need `RAKUB_ENC_KEY`; without it they are reported, not stored.

## Mapping

| Old | This system |
|---|---|
| `division` 8201/8202, `dao` 8301/8302 | offices `division` / `div_audit` under the head office |
| `zone` 80xx, `zao` 81xx | `zone` under its division / `zone_audit` under its div. audit office |
| `branches` type 1 | `branch` under its zone |
| `branches` type 3 (HO departments) | `hr.departments` of the head office |
| `branches` 9919 | `training_institute` |
| branches 1263, 2000 (only in postings, zone 9999) | `other` under the head office |
| `designation` + names used in `personal` | `hr.designations` (existing matched by name) |
| `personal` | employee, name, permanent + mailing address, present posting, class, status, quotas, PF account, JAIBB/DAIBB, NID/E-TIN, salary account |
| `education` | `hr.employee_education` |
| `training` | `hr.employee_external_trainings` |
| `transfer`, `promotion_history`, `reward`, `lien` | `hr.service_book_legacy` (entries before the present posting) |
| promotions after the present posting began | the posting is split at the promotion date |

Rules forced by the current system:

- Offices at division/zone/branch level need a district: divisions and zones take the
  district they are named after; a branch takes its zone's district.
- `dob_source` = `ssc` and `file_post_code` = parameter default (the system's own defaults
  for a new employee). PRL and retirement dates are computed by the system's rule.
- Old `PersonalFileNo` kept when unique; duplicates get the system number (reported).
- Status: Permanent/Regular/Active/Temporary/Deputation = employed; Resign, Retired,
  Dismissed, Suspended map by name. The old system has no date for these changes, so the
  status row starts at joining with a reason saying so; Retired uses the old retirement
  date when it is in the past.
- Class: Temporary, Deputation, "(Outsourcing)" designations, else permanent.
- Post: Manager, Second Officer, Field Officer, Cashier from `official_desig` where the
  office level allows it; else `other`.
- Appointed office: the 'from' office of the earliest transfer, else the present office.
- Education: passing year = a year typed in the old `duration`, else the end year of
  `Session`; rows with neither are reported (the old screen had no passing year).

## Not loaded (listed in legacy_unmapped_fields.csv)

Office e-mail/mobile, telephone, parents' contacts, passport, birth certificate, birth
place, hobby, extra-curricular, surety, cash security, benevolent no., police
verification, study permission, spouse details other than the name, children, pay scale
and basic pay, PF rate, photos and signatures. The login tables (`users`, `admin_users`)
are never read.

## Tests

`backend/tests/test_b450_legacy_mapping.py`: dump reader and value mapping (no database).

## Dry run and final decision (2026-12-04)

Dry run on the full dump: 3,582 of 4,658 employees load; 1,076 are left out because
fields this system requires are empty in the old data (joining date 753, parents/gender
165, permanent address 105, other 53). User decision: keep it this way; those people are
fixed in the old data or entered by hand, and a re-run adds them.

The saving run (`--commit`) is started by the user, with `RAKUB_ENC_KEY` set in their own
terminal: an employee loaded without the key keeps no NID / E-TIN / salary account, and a
re-run skips employees that already exist.

## Upload screen (2026-12-04, user request)

Settings > Data Upload > "Old HR system database (.sql dump)" (frontend
components/admin/LegacyUpload.tsx). Same import as the command, run on the server in the
background (app/legacy/jobs.py), recorded in the audit log under the signed-in user:

    POST /api/v1/admin/legacy-import                     upload (max 512 MB), starts the check
    GET  /api/v1/admin/legacy-import/{job_id}            state, counts, problem summary
    POST /api/v1/admin/legacy-import/{job_id}/commit     import the checked file
    GET  /api/v1/admin/legacy-import/{job_id}/files/{name}  problem reports (CSV)

Needs employee_records create and organisation create. The dump and reports are kept in
<file store>/legacy_import/<job id>/; the dump is removed after a successful import.
NID / E-TIN / salary account use the server's RAKUB_ENC_KEY. Test b451.
