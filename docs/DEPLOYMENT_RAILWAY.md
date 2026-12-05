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

## 2. Passwords and keys you will need

Make these yourself (for example a password manager's generator) and keep them safe.
They are typed only into Railway's Variables screen, never into a file.

| Name | Rule |
|---|---|
| `OWNER_PW`  | password for `rakub_owner` |
| `APP_PW`    | password for `rakub_app` |
| `REPORT_PW` | password for `rakub_report` |
| `RAKUB_ENC_KEY` | at least 32 characters. **Losing it loses every encrypted NID, E-TIN and bank account number for good.** |
| `RAKUB_SESSION_SECRET` | at least 32 characters |

Use letters and digits only in the three database passwords, so they can sit inside a
connection URL without escaping.

## 3. Steps

### 3.1 Project and database
1. Railway > New Project > **Deploy PostgreSQL**. Rename the service to `Postgres`.
   Check that its version is 16 or newer.
2. In `Postgres` > Settings > Networking, turn on the **TCP Proxy** (needed once, for
   step 3.2). Note the public host and port shown in the Connect tab.

### 3.2 Roles and database (once, from your PC)
In Git Bash or PowerShell in `D:\RHRM` (psql 16+ installed):

```
psql -X "postgresql://postgres:<postgres password>@<public host>:<port>/railway" -v ON_ERROR_STOP=1 -v db_name=rakub_hr -v owner_pw=<OWNER_PW> -v app_pw=<APP_PW> -v report_pw=<REPORT_PW> -f db/bootstrap/010_cloud_roles_and_db.sql
```

It must end with "Bootstrap complete". You may turn the TCP Proxy off again afterwards.

### 3.3 Services from GitHub
For each service below: in the project, **New > GitHub Repo > basher321/RHRM**, choose
the branch, rename the service, then in **Settings > Config-as-code** set the config file
path from the table in section 1. Add the variables **before** the first deploy (use
"Raw editor"). `${{Postgres.PGHOST}}` and `${{Postgres.PGPORT}}` are Railway references to
the database's private address: type them exactly like that.

**migrate**
```
PGHOST=${{Postgres.PGHOST}}
PGPORT=${{Postgres.PGPORT}}
PGDATABASE=rakub_hr
PGUSER=rakub_owner
PGPASSWORD=<OWNER_PW>
RAKUB_MIGRATE_SEED=1
```
Deploy it and read its log: every migration `APPLIED`, every seed `SEEDED`, then
"Migrations complete." **Then delete the `RAKUB_MIGRATE_SEED` variable** so later deploys
run only new migrations. (Seed files are meant for the first setup only.)

**backend**
```
PORT=8000
RAKUB_ENV=production
RAKUB_DB_DSN=postgresql://rakub_app:<APP_PW>@${{Postgres.PGHOST}}:${{Postgres.PGPORT}}/rakub_hr
RAKUB_ENC_KEY=<RAKUB_ENC_KEY>
RAKUB_SESSION_SECRET=<RAKUB_SESSION_SECRET>
RAKUB_REQUIRE_HTTPS=false
RAKUB_FILE_STORE_DIR=/data/files
RAKUB_SSO_MODE=off
```
Then: right-click the service > **Attach Volume**, mount path `/data`.
Do **not** generate a public domain for the backend.
(`RAKUB_REQUIRE_HTTPS=false` is safe only because the backend has no public domain;
the session cookie is still marked Secure.)

**frontend**
```
RAKUB_BACKEND_URL=http://${{backend.RAILWAY_PRIVATE_DOMAIN}}:8000
```
Then Settings > Networking > **Generate Domain**. This is the address users open.
If you rename the backend service, change `backend` in this reference too, and redeploy
the frontend (the address is fixed when the frontend is built).

**jobs-daily, jobs-monthly, jobs-yearly** (the same variables for each)
```
RAKUB_ENV=production
RAKUB_DB_DSN=postgresql://rakub_app:<APP_PW>@${{Postgres.PGHOST}}:${{Postgres.PGPORT}}/rakub_hr
RAKUB_ENC_KEY=<RAKUB_ENC_KEY>
RAKUB_SESSION_SECRET=<RAKUB_SESSION_SECRET>
```
Optional, for the daily database health check (runs as rakub_owner), on `jobs-daily` only:
```
RAKUB_BACKUP_DB_DSN=postgresql://rakub_owner:<OWNER_PW>@${{Postgres.PGHOST}}:${{Postgres.PGPORT}}/rakub_hr
```

### 3.4 First sign-in
1. Set the superadmin password once: backend service > the latest deployment >
   **SSH** (or `railway ssh --service backend` with the Railway CLI), then
   `python -m app.cli set-superadmin-password` and type the password twice.
2. Open the frontend URL and sign in as `superadmin`.
3. Create the Head Office (setup screens > Offices, office level Head Office) before Settings > Data Upload >
   Old HR system database: the import needs an active head office.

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
