-- 010_cloud_roles_and_db.sql
-- One-time setup on a hosted PostgreSQL (Railway, spec 48), run by the user as the
-- server's superuser (on Railway: postgres). Not a migration.
--
-- The same as 000_create_roles_and_db.sql, except that the database name is a psql
-- variable, so the hosted database is not called rakub_hr_dev.
-- Creates roles rakub_owner, rakub_app, rakub_report and database :db_name.
-- Passwords come from psql variables and are never written in this file.
--
-- Usage (any shell with psql 16+; values come from Railway's Postgres "Connect" tab):
--   psql -X "postgresql://postgres:<postgres password>@<public host>:<port>/railway" \
--        -v ON_ERROR_STOP=1 -v db_name=rakub_hr \
--        -v owner_pw=... -v app_pw=... -v report_pw=... \
--        -f db/bootstrap/010_cloud_roles_and_db.sql
--
-- Safe to re-run: existing roles are kept (their attributes and passwords are reset to
-- the values given), an existing database is left alone.

\set ON_ERROR_STOP 1
\set ECHO none

\if :{?db_name}
\else
  \echo 'ERROR: pass -v db_name=... (for example rakub_hr)'
  \quit
\endif
\if :{?owner_pw}
\else
  \echo 'ERROR: pass -v owner_pw=... (password for rakub_owner)'
  \quit
\endif
\if :{?app_pw}
\else
  \echo 'ERROR: pass -v app_pw=... (password for rakub_app)'
  \quit
\endif
\if :{?report_pw}
\else
  \echo 'ERROR: pass -v report_pw=... (password for rakub_report)'
  \quit
\endif

DO $$
BEGIN
  IF current_setting('server_version_num')::int < 160000 THEN
    RAISE EXCEPTION 'PostgreSQL 16 or newer is required (found %)', current_setting('server_version');
  END IF;
  IF NOT (SELECT rolsuper FROM pg_roles WHERE rolname = current_user) THEN
    RAISE EXCEPTION 'Run this script as a superuser (current user: %)', current_user;
  END IF;
END
$$;

-- Roles -------------------------------------------------------------------------------

SELECT 'CREATE ROLE rakub_owner'
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rakub_owner') \gexec
SELECT 'CREATE ROLE rakub_app'
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rakub_app') \gexec
SELECT 'CREATE ROLE rakub_report'
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rakub_report') \gexec

SELECT format('ALTER ROLE rakub_owner LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD %L', :'owner_pw') \gexec
SELECT format('ALTER ROLE rakub_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD %L', :'app_pw') \gexec
SELECT format('ALTER ROLE rakub_report LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD %L', :'report_pw') \gexec

ALTER ROLE rakub_app SET search_path = hr, public;
ALTER ROLE rakub_report SET search_path = hr, public;

-- Database ----------------------------------------------------------------------------

SELECT format('CREATE DATABASE %I OWNER rakub_owner ENCODING ''UTF8'' TEMPLATE template0', :'db_name')
 WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'db_name') \gexec

SELECT format('REVOKE CONNECT ON DATABASE %I FROM PUBLIC', :'db_name') \gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO rakub_owner, rakub_app, rakub_report', :'db_name') \gexec

\echo 'Bootstrap complete: roles rakub_owner, rakub_app, rakub_report and the database are ready.'
