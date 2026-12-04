# RAKUB HR Payroll - backend

FastAPI service on top of the PostgreSQL database in `db/`. The database holds the
business rules; the backend sets the user context on every request and calls `hr`
views and functions.

## 1. Before you start

- Windows with Python 3.12, and PostgreSQL 16 running locally with `rakub_hr_dev`
  migrated (`db\tools\migrate.ps1 -Seed`).
- The project virtual environment `D:\RHRM\.venv` (Python 3.12).
- A `pgpass.conf` entry for `rakub_app`, so connection strings need no password.

## 2. Install the packages

From `D:\RHRM`:

```powershell
powershell -ExecutionPolicy Bypass -File backend\tools\setup.ps1
```

The script uses `.venv`, shows the packages from `requirements.txt` and asks before it
runs `pip install -r requirements.txt`.

## 3. Settings

The backend reads environment variables with the prefix `RAKUB_`, then the project
`.env` (`D:\RHRM\.env`), then `backend\.env` if it exists. `backend\.env.example` lists
every name with a dummy value. You need at least:

| Variable | Meaning |
|---|---|
| `RAKUB_DB_DSN` | Connection as `rakub_app`, e.g. `postgresql://rakub_app@localhost:5432/rakub_hr_dev` |
| `RAKUB_TEST_DB_DSN` | The same, used only by the tests |
| `RAKUB_ENC_KEY` | 32 or more random characters (required in production) |
| `RAKUB_SESSION_SECRET` | 32 or more random characters, always required (signs CSRF tokens) |
| `RAKUB_COOKIE_SECURE` | `true` sends the session cookie over HTTPS only; defaults to `true` in production |
| `RAKUB_ENV` | `development`, `test` or `production` |

Generate a secret with
`.venv\Scripts\python.exe -c "import secrets; print(secrets.token_urlsafe(48))"`.
Changing `RAKUB_SESSION_SECRET` invalidates the CSRF tokens of open browser sessions
(users sign in again). Session timeouts and password rules are not settings: they are
`hr.system_parameters` (`session_timeout_minutes`, `session_absolute_hours`,
`password_min_length`, `password_expiry_days`, `password_history_count`).

Never commit `.env` and never put real secrets in `.env.example`. If a required
setting is missing, the server stops with a message that names the variable.

## 4. Run the development server

```powershell
powershell -ExecutionPolicy Bypass -File backend\tools\dev.ps1
```

- http://127.0.0.1:8000/api/v1/health - liveness (no database)
- http://127.0.0.1:8000/api/v1/health/ready - database and migrations
- http://127.0.0.1:8000/api/v1/version - version and environment
- http://127.0.0.1:8000/api/docs - API documentation (development only)

Send `Accept: application/xml` to get any response, including errors, as XML.

## 5. First-time setup: the superadmin password

The database seed creates the user `superadmin` disabled and without a password. Set
its first password once, from `D:\RHRM\backend`:

```powershell
..\.venv\Scripts\python.exe -m app.cli set-superadmin-password
```

It asks for the password twice (nothing is shown while typing), checks the password
rules (at least `password_min_length` characters, a letter and a digit, not containing
the username), and prints `superadmin password set - sign in and change it`. Running it
again answers that superadmin is already initialised; after that, passwords change only
through `POST /api/v1/auth/change-password` or an administrator's reset.

Then sign in and change the password (with the development server running; in
production use the frontend):

```powershell
$api = 'http://127.0.0.1:8000/api/v1/auth'
$login = Invoke-RestMethod -Method Post "$api/login" -Headers @{ 'X-Client-Type' = 'api' } `
  -ContentType 'application/json' -Body (@{ username = 'superadmin'; password = Read-Host 'Password' } | ConvertTo-Json)
$auth = @{ Authorization = "Bearer $($login.token)" }
$login.must_change_password          # True: every other endpoint answers 403 until changed
Invoke-RestMethod -Method Post "$api/change-password" -Headers $auth -ContentType 'application/json' `
  -Body (@{ current_password = Read-Host 'Current'; new_password = Read-Host 'New' } | ConvertTo-Json)
(Invoke-RestMethod "$api/me" -Headers $auth).permissions   # every resource, every action
```

## 6. Sign-in and access checks

- `POST /api/v1/auth/login` sets the session cookie (`rakub_session`: HttpOnly,
  SameSite=Strict, no expiry date, so it ends with the browser) and returns the user,
  `must_change_password`, `password_expired` and `csrf_token`. Clients that send
  `X-Client-Type: api` also get `token`, to send as `Authorization: Bearer <token>`.
- Cookie-authenticated `POST`, `PUT`, `PATCH` and `DELETE` requests must send the
  `csrf_token` in `X-CSRF-Token` (else 403 `csrf_failed`); Bearer requests need not.
- A wrong password, an unknown user and a disabled user all get the same 401
  `invalid_credentials`. After `max_failed_logins` failures the account is locked for
  `lockout_minutes` (423 `account_locked`, with `locked_until`).
- Sessions end after `session_timeout_minutes` without a request or
  `session_absolute_hours` after sign-in (401 `not_authenticated`).
  `GET /api/v1/auth/session` returns the time left and keeps the session alive.
- While `must_change_password` or `password_expired` is true, every endpoint except
  `GET /auth/me`, `GET /auth/session`, `POST /auth/change-password` and
  `POST /auth/logout` answers 403 `password_change_required`.
- `GET /api/v1/auth/me` returns the user, roles, permissions (`{resource: [actions]}`)
  and menu, for the frontend to build its navigation.
- Administrators with `users_roles` edit: `POST /api/v1/users/{id}/reset-password`
  (returns a temporary password once; the user must change it) and
  `POST /api/v1/users/{id}/unlock`.
- In code, protect an endpoint with `CurrentUserDep` or
  `Depends(require('resource', 'action'))` from `app.security.deps`, and run its SQL on
  `auth.conn` (the request's transaction, with `app.user_id` set for RLS and audit).

## 7. Run the checks and tests

```powershell
powershell -ExecutionPolicy Bypass -File backend\tools\test.ps1
```

This runs `ruff check` and then all tests. Each test works inside a transaction that
is rolled back, so nothing is left in the database. Extra arguments go to pytest, for
example `backend\tools\test.ps1 -k b06 -v`.

## 8. Error format

Every error is returned as:

```json
{"error": {"code": "rule_violation", "message": "...", "detail": null, "request_id": "..."}}
```

| Database error (SQLSTATE) | HTTP | code |
|---|---|---|
| 42501, row-level security | 403 | `forbidden` |
| 23505, 23503 | 409 | `conflict` |
| 23514, 23P01, 23502, 22xxx, P0001 | 422 | `rule_violation` (database message) |
| 57014 | 503 | `timeout` |
| anything else | 500 | `internal_error` (generic message; details in the log) |

Invalid input gives 422 `invalid_input`; an unknown route gives 404 `not_found`. Every
response carries `X-Request-ID`; quote it when reporting a problem.

## 9. Report files, letters and e-mail (spec 41)

PDF files are printed by headless Chromium through Playwright. After installing the
packages, install the browser once on each server (about 150 MB; an offline copy of the
`ms-playwright` folder can be used on a server without internet):

```powershell
D:\RHRM\.venv\Scripts\python.exe -m playwright install chromium
```

The Bengali font (Noto Sans Bengali, SIL Open Font Licence, `app/fonts/OFL.txt`) is
bundled, so reports need no internet. Files are written under
`RAKUB_FILE_STORE_DIR\reports\<yyyy>\<mm>\` and can be downloaded by the user who ran them
until `report_file_retention_days` (a system parameter) has passed.

Settings (environment variables; put them in the server's `.env`, never in the code):

| Variable | Default | Meaning |
|---|---|---|
| `RAKUB_REPORT_WORKERS` | 4 | report files produced at the same time |
| `RAKUB_SMTP_HOST` | (none) | mail server; without it e-mail requests answer 503 `email_not_configured` |
| `RAKUB_SMTP_PORT` | 587 | |
| `RAKUB_SMTP_USER`, `RAKUB_SMTP_PASSWORD` | (none) | sign-in for the mail server (the password is a secret) |
| `RAKUB_SMTP_FROM` | hrms@rakub.org.bd | sender address (CONFIRM WITH RAKUB) |
| `RAKUB_SMTP_USE_TLS` | true | STARTTLS |

Report files may be e-mailed only to a registered user's address or to the domains in the
`report_email_domains` parameter. The bank salary file format is one function,
`app/reporting/bank_file.py` (`BANK_FILE_COLUMNS`); change it there when the bank confirms its
format.

## 10. Scheduled jobs, backups, log files and single sign-on (spec 42)

Jobs run as `svc_scheduler` and record every run in `hr.job_runs`:

```powershell
cd D:\RHRM\backend
..\.venv\Scripts\python.exe -m app.jobs --list
..\.venv\Scripts\python.exe -m app.jobs health          # exit 0 ok/skipped, 1 failed
..\.venv\Scripts\python.exe -m app.jobs attendance --date 2026-11-25 --manual
```

Backups (`docs/BACKUP_RESTORE.md`):

```powershell
powershell -ExecutionPolicy Bypass -File backend\tools\backup_now.ps1   # manual run + verify
..\.venv\Scripts\python.exe -m app.backup verify --id 12
```

`backend\tools\register_tasks.ps1 -RunAsUser RAKUB\svc_hrms` shows the Windows scheduled
tasks and asks before creating them. Administrators see job and backup status at
`/api/v1/ops/jobs`, `/ops/job-runs`, `/ops/backups` (audit_trail view) and can start a job
with `POST /api/v1/ops/jobs/{job_code}/run` (audit_trail edit).

| Variable | Default | Meaning |
|---|---|---|
| `RAKUB_BACKUP_DIR` | (none) | backup folder (outside the project; ideally another disk) |
| `RAKUB_BACKUP_DB_DSN` | (none) | `postgresql://rakub_owner@<host>:5432/<db>` - NO password: it comes from pgpass.conf; also used by the `health` job |
| `RAKUB_PG_BIN` | PATH / newest PostgreSQL | folder of `pg_dump.exe` and `pg_restore.exe` |
| `RAKUB_BACKUP_KEEP_DAILY` / `_WEEKLY` / `_MONTHLY` / `_MANUAL` | 14 / 8 / 12 / 10 | backup folders kept per kind |
| `RAKUB_LOG_DIR` | (none) | also write JSON logs to `<dir>\rakub.log`, rotated at midnight |
| `RAKUB_LOG_KEEP_DAYS` | 30 | rotated log files kept |
| `RAKUB_SSO_MODE` | off | `off`, `iis_windows` or `ldap` (`docs/SSO_SETUP.md`) |
| `RAKUB_SSO_PROXY_SECRET` | (none) | iis_windows: shared secret IIS sends in `X-SSO-Proxy-Secret` (32+ characters, a secret) |
| `RAKUB_LDAP_URL`, `RAKUB_LDAP_DOMAIN` | (none) | ldap: `ldaps://dc1.rakub.local:636` and the NetBIOS domain |
