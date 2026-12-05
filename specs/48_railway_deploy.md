# Spec 48 - Deploy on Railway

Written by Claude on 2026-12-05 at the user's request ("deploy the full project on
Railway from GitHub"). Railway is used as a hosted test / demo environment. Real RAKUB
employee data goes there only after RAKUB's compliance approval (Railway has no region
in Bangladesh).

## Goal

The whole system (PostgreSQL, FastAPI backend, Next.js frontend, scheduled jobs) runs on
Railway, built from the GitHub repository, with no change to how it runs on a developer
PC.

## Scope

New files only, plus documentation:

1. `.dockerignore` (repo root): keep secrets, virtual environments, node_modules,
   build output, tests and reference documents out of the images.
2. `deploy/backend.Dockerfile` (build context = repo root): Python 3.12, the packages in
   `requirements.txt`, Chromium for PDF output (`playwright install --with-deps`), the
   PostgreSQL client (psql, pg_dump), `backend/` and `db/`. Starts
   `uvicorn app.main:create_app --factory` on `$PORT`, listening on IPv4 and IPv6
   (Railway private network). Creates `RAKUB_FILE_STORE_DIR` on start (Railway Volume).
3. `deploy/frontend.Dockerfile` (build context = repo root): Node 22, `npm ci`,
   `next build` with `RAKUB_BACKEND_URL` as a build argument (the `/api` rewrite is fixed
   at build time), `next start` on `$PORT`.
4. `db/tools/migrate.sh`: Linux version of `migrate.ps1` (same rules: filename order,
   `hr.schema_migrations`, SHA-256 check, stop on first error, `--seed`). Connection from
   the standard libpq variables (`PGHOST`, `PGPORT`, `PGUSER`, `PGPASSWORD`,
   `PGDATABASE`); never prints the password. Sample data is not supported here.
5. `db/bootstrap/010_cloud_roles_and_db.sql`: the same as `000_create_roles_and_db.sql`
   but the database name is a psql variable (`-v db_name=rakub_hr`). Run by the migrate
   service (item 9) as Railway's `postgres` superuser; safe to repeat.
6. `deploy/run_jobs.sh daily|monthly|yearly`: runs the spec 42 jobs of that group one
   after another with `python -m app.jobs <code>`; carries on after a failure, exits 1
   if any failed. `health` runs only when `RAKUB_BACKUP_DB_DSN` is set.
7. Railway config-as-code files `deploy/railway/*.json`, one per service:
   - `backend.json`  web service, health check `/api/v1/health`.
   - `frontend.json` web service, health check `/login`.
   - `migrate.json`  same image as the backend; start command
     `deploy/railway_setup.sh`, never restarted. Holds the `rakub_owner` and `postgres`
     passwords so the backend does not.
   - `jobs-daily.json`   cron `30 18 * * *`  (00:30 Asia/Dhaka).
   - `jobs-monthly.json` cron `15 0 1 * *`   (06:15 Asia/Dhaka on day 1).
   - `jobs-yearly.json`  cron `15 0 1 1 *`   (06:15 Asia/Dhaka on 1 January).
   Railway cron runs in UTC; Dhaka is UTC+6. Monthly and yearly jobs move from about
   02:30-04:00 to 06:15 Dhaka so that they still run on day 1 in Dhaka.
8. `docs/DEPLOYMENT_RAILWAY.md`: step-by-step guide and the list of variables.
9. `deploy/railway_setup.sh` (added at the user's request "Railway should do
   everything"): on every deploy of the migrate service runs the cloud bootstrap as
   Railway's `postgres` superuser, then `migrate.sh`. On the first install (no
   `hr.schema_migrations` yet) it also loads `db/seed/*.sql`, runs
   `deploy/first_setup.sql` (an active Head Office HO-0001 when none exists) and, when
   `RAKUB_SUPERADMIN_PASSWORD` is set, `deploy/set_superadmin.py` (the non-interactive
   form of `app.cli set-superadmin-password`; superadmin must change it at first
   sign-in; nothing changes when it is already set).

## Decisions

- The backend has no public domain. Browsers reach only the frontend; Next.js passes
  `/api/*` to the backend over Railway's private network, so the session cookie stays
  same-origin (as on a PC). Because the backend is private, `RAKUB_REQUIRE_HTTPS=false`
  (Railway's edge serves the frontend over HTTPS only); `RAKUB_COOKIE_SECURE` stays true.
- Uploaded documents: Railway Volume mounted at `/data` on the backend,
  `RAKUB_FILE_STORE_DIR=/data/files`.
- Backups: Railway's own PostgreSQL and Volume backups. The spec 42 backup tool
  (`python -m app.backup`) is not scheduled on Railway.
- Single sign-on (IIS / LDAP) is not available on Railway: `RAKUB_SSO_MODE=off`.
- Passwords, `RAKUB_ENC_KEY` and `RAKUB_SESSION_SECRET` are entered by the user in
  Railway's variables screen. They are never written in any file in the repository.
- Passwords and keys live in Railway shared variables and are referenced by the
  services (`${{shared.NAME}}`).
- Claude does not connect to Railway or its database (CLAUDE.md). The user creates the
  services in the Railway dashboard; everything else runs inside Railway.

## Out of scope

No change to application code, migrations or the developer setup. No sample data on
Railway. No custom domain.
