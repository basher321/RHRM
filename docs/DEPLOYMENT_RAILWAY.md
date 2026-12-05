# Deploying RAKUB HR Payroll on Railway (spec 48)

Railway builds every service from the GitHub repository. This guide is for a hosted
test / demo environment. Load real RAKUB employee data only after RAKUB's compliance
approval: Railway has no region in Bangladesh.

## 1. What runs where

| Railway service | Built from | Config file (Settings > Config-as-code) | Public URL |
|---|---|---|---|
| `Postgres`     | Railway PostgreSQL template | - | no |
| `backend`      | `deploy/backend.Dockerfile`  | `deploy/railway/backend.json`      | **no** (private only) |
| `frontend`     | `deploy/frontend.Dockerfile` | `deploy/railway/frontend.json`     | yes |
| `migrate`      | `deploy/backend.Dockerfile`  | `deploy/railway/migrate.json`      | no |
| `jobs-daily`   | `deploy/backend.Dockerfile`  | `deploy/railway/jobs-daily.json`   | no |
| `jobs-monthly` | `deploy/backend.Dockerfile`  | `deploy/railway/jobs-monthly.json` | no |
| `jobs-yearly`  | `deploy/backend.Dockerfile`  | `deploy/railway/jobs-yearly.json`  | no |

Browsers reach only the frontend. Next.js passes `/api/*` to the backend over Railway's
private network, so the login cookie stays on one site and no CORS setting is needed.

Cron times are UTC (Dhaka = UTC+6):
- `jobs-daily`   18:30 UTC = 00:30 Dhaka: refresh_current, prl_retirement, attendance,
  cleanup (+ health when `RAKUB_BACKUP_DB_DSN` is set).
- `jobs-monthly` 00:15 UTC on day 1 = 06:15 Dhaka on day 1: leave_accrual,
  welfare_monthly, loan_interest, archive.
- `jobs-yearly`  00:15 UTC on 1 January: casual_year.

## 2. Passwords and keys (Railway shared variables)

Make these yourself (for example with a password manager's generator) and keep a safe
copy. Enter them once in Railway: **Project Settings > Shared Variables**. Never put them
in a file in the repository.

| Shared variable | Rule |
|---|---|
| `RAKUB_OWNER_PW`  | password for `rakub_owner` (letters and digits only) |
| `RAKUB_APP_PW`    | password for `rakub_app` (letters and digits only) |
| `RAKUB_REPORT_PW` | password for `rakub_report` (letters and digits only) |
| `RAKUB_ENC_KEY`   | at least 32 characters. **Losing it loses every encrypted NID, E-TIN and bank account number for good.** |
| `RAKUB_SESSION_SECRET` | at least 32 characters |
| `RAKUB_SUPERADMIN_PASSWORD` | first password of `superadmin`; at least 10 characters with letters and digits, not containing "superadmin". You must change it at first sign-in. |

## 3. Steps (all in the Railway dashboard)

### 3.1 Database
Railway > New Project > **Deploy PostgreSQL**. Keep the service name `Postgres` and
check that its version is 16 or newer. Then add the shared variables of section 2.

### 3.2 Services from GitHub
For each service below: **New > GitHub Repo > basher321/RHRM** (branch `main`), rename
the service, set **Settings > Config-as-code** to the file in the table of section 1,
paste the variables (Variables > Raw editor), then deploy. Type the `${{...}}` references
exactly as written: Railway fills them in.

**1. migrate** (deploy this one first and wait until it finishes)
```
RAKUB_SUPERUSER_URL=${{Postgres.DATABASE_URL}}
PGHOST=${{Postgres.PGHOST}}
PGPORT=${{Postgres.PGPORT}}
RAKUB_DB_NAME=rakub_hr
RAKUB_OWNER_PW=${{shared.RAKUB_OWNER_PW}}
RAKUB_APP_PW=${{shared.RAKUB_APP_PW}}
RAKUB_REPORT_PW=${{shared.RAKUB_REPORT_PW}}
RAKUB_SUPERADMIN_PASSWORD=${{shared.RAKUB_SUPERADMIN_PASSWORD}}
```
It runs `deploy/railway_setup.sh` by itself: creates the roles and the `rakub_hr`
database, applies every migration, and on the first install loads the starter data,
creates an active Head Office (HO-0001, rename it later on the Offices screen) and sets
the superadmin password. The log ends with "Railway database setup complete." On later
deploys it only applies new migrations. If the first install stopped part-way, fix the
cause, add `RAKUB_MIGRATE_SEED=1`, redeploy once, then remove that variable.

**2. backend**
```
PORT=8000
RAKUB_ENV=production
RAKUB_DB_DSN=postgresql://rakub_app:${{shared.RAKUB_APP_PW}}@${{Postgres.PGHOST}}:${{Postgres.PGPORT}}/rakub_hr
RAKUB_ENC_KEY=${{shared.RAKUB_ENC_KEY}}
RAKUB_SESSION_SECRET=${{shared.RAKUB_SESSION_SECRET}}
RAKUB_REQUIRE_HTTPS=false
RAKUB_FILE_STORE_DIR=/data/files
RAKUB_SSO_MODE=off
```
Right-click the service > **Attach Volume**, mount path `/data`.
Do **not** generate a public domain for the backend. (`RAKUB_REQUIRE_HTTPS=false` is
safe only because the backend has no public domain; the session cookie stays Secure.)

**3. frontend**
```
RAKUB_BACKEND_URL=http://${{backend.RAILWAY_PRIVATE_DOMAIN}}:8000
```
Settings > Networking > **Generate Domain**. This is the address users open.
If you rename the backend service, change `backend` in this reference and redeploy the
frontend (the address is fixed when the frontend is built).

**4. jobs-daily, jobs-monthly, jobs-yearly** (the same variables for each)
```
RAKUB_ENV=production
RAKUB_DB_DSN=postgresql://rakub_app:${{shared.RAKUB_APP_PW}}@${{Postgres.PGHOST}}:${{Postgres.PGPORT}}/rakub_hr
RAKUB_ENC_KEY=${{shared.RAKUB_ENC_KEY}}
RAKUB_SESSION_SECRET=${{shared.RAKUB_SESSION_SECRET}}
```
On `jobs-daily` only, for the daily database health check (runs as rakub_owner):
```
RAKUB_BACKUP_DB_DSN=postgresql://rakub_owner:${{shared.RAKUB_OWNER_PW}}@${{Postgres.PGHOST}}:${{Postgres.PGPORT}}/rakub_hr
```

### 3.3 First sign-in
Open the frontend URL, sign in as `superadmin` with `RAKUB_SUPERADMIN_PASSWORD`, and set
a new password when asked. Then load the old HR data from Settings > Data Upload > Old
HR system database.

## 4. Every later update

Push to the branch Railway watches. Each service rebuilds when files it watches change
(`watchPatterns` in its config file). `migrate` runs new migrations by itself. If a push
has a new migration **and** backend code that needs it, open the backend's deployment
after `migrate` has finished and press **Redeploy**, so the backend starts on the new
schema.

## 5. Backups

Use Railway's own backups: `Postgres` > Backups (scheduled backups), and the backend
Volume's backups. The spec 42 backup tool (`python -m app.backup`) is not scheduled on
Railway. Restores go into a separate database, never over the live one (CLAUDE.md).

## 6. Known limits on Railway

- Single sign-on (IIS / LDAP) is not available: users sign in with passwords.
- The daily `cleanup` job runs in its own container and cannot see the backend's
  Volume, so expired report files are marked removed in the database but stay on the
  Volume. They are small; remove `/data/files` report folders by hand if space runs low.
- Very large uploads (the old HR system dump) can hit Railway's request time limit; if
  the upload stops, split or compress the dump, or import from the backend's SSH shell
  with `python -m app.cli legacy-import`.
- Railway's regions are outside Bangladesh (see the top of this file).
