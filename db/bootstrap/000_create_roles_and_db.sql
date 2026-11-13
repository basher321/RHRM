-- 000_create_roles_and_db.sql
-- One-time setup, run by the user as the postgres superuser. Not a migration.
--
-- Creates roles rakub_owner, rakub_app, rakub_report and database rakub_hr_dev.
-- Passwords come from psql variables and are never written in this file. They must
-- match the entries in your pgpass.conf.
--
-- Usage (PowerShell, from the project root):
--   psql -X -h localhost -U postgres -d postgres -v ON_ERROR_STOP=1 `
--        -v owner_pw=... -v app_pw=... -v report_pw=... `
--        -f db/bootstrap/000_create_roles_and_db.sql
--
-- Safe to re-run: existing roles are kept (their attributes and passwords are reset to
-- the values given), an existing database is left alone.

\set ON_ERROR_STOP 1
\set ECHO none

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

-- Changing another role's settings needs superuser, so this lives here rather than in
-- migration 001 (rakub_owner is not allowed to do it).
ALTER ROLE rakub_app SET search_path = hr, public;
ALTER ROLE rakub_report SET search_path = hr, public;

-- Database ----------------------------------------------------------------------------

SELECT 'CREATE DATABASE rakub_hr_dev OWNER rakub_owner ENCODING ''UTF8'' TEMPLATE template0'
 WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'rakub_hr_dev') \gexec

REVOKE CONNECT ON DATABASE rakub_hr_dev FROM PUBLIC;
GRANT CONNECT ON DATABASE rakub_hr_dev TO rakub_owner, rakub_app, rakub_report;

\echo 'Bootstrap complete: roles rakub_owner, rakub_app, rakub_report and database rakub_hr_dev are ready.'
