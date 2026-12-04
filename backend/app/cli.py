"""Command-line tasks for administrators.

    python -m app.cli set-superadmin-password

set-superadmin-password: first-time setup. Asks twice for the password (hidden input),
checks it against the password policy (password_min_length from hr.system_parameters),
hashes it with argon2id and calls hr.bootstrap_superadmin over a normal rakub_app
connection (RAKUB_DB_DSN). Works only once: afterwards the database answers 'already
initialised'. The password is never printed, logged or stored in plain form.

    python -m app.cli legacy-import --dump <id.sql> --out <folder> [--commit]

legacy-import: loads the old HR system's dump (spec 45, app.legacy.importer). A dry run
unless --commit; the problem report and the list of old fields with no place in this
system are written to --out.
"""

import argparse
import getpass
import sys
import uuid
from pathlib import Path

import psycopg

from app import dev_defaults
from app.config import SettingsError, load_settings
from app.security import passwords

SUPERADMIN = "superadmin"


def _fail(message: str) -> int:
    print(message, file=sys.stderr)
    return 1


def set_superadmin_password() -> int:
    dev_defaults.fill_missing()
    try:
        settings = load_settings()
    except SettingsError as exc:
        return _fail(str(exc))
    passwords.configure(settings.argon2_time_cost, settings.argon2_memory_cost, settings.argon2_parallelism)

    try:
        with psycopg.connect(
            settings.db_dsn.get_secret_value(), application_name="rakub-cli", connect_timeout=10
        ) as conn:
            with conn.transaction():
                row = conn.execute("SELECT hr.param('password_min_length')::int").fetchone()
            min_length = int(row[0]) if row else 10

            first = getpass.getpass("New superadmin password: ")
            second = getpass.getpass("Type it again: ")
            if first != second:
                return _fail("The two passwords differ - nothing changed.")
            problems = passwords.check_policy(first, SUPERADMIN, min_length)
            if problems:
                lines = [f"  - it {passwords.describe(p, min_length)}" for p in problems]
                return _fail("The password does not meet the password rules:\n" + "\n".join(lines))

            new_hash = passwords.hash_password(first)
            with conn.transaction():
                conn.execute(
                    "SELECT set_config('app.request_id', %s, true), set_config('app.client_ip', 'cli', true)",
                    (str(uuid.uuid4()),),
                )
                conn.execute("SELECT hr.bootstrap_superadmin(%s)", (new_hash,))
    except psycopg.Error as exc:
        message = (exc.diag.message_primary if exc.diag else None) or type(exc).__name__
        if "already initialised" in message:
            return _fail(
                "superadmin is already initialised - nothing changed. "
                "Sign in and use 'change password', or ask an administrator to reset it."
            )
        return _fail(f"Database error: {message}")

    print("superadmin password set - sign in and change it")
    return 0


def legacy_import(dump: str, out: str, commit: bool) -> int:
    from app.legacy import importer  # noqa: PLC0415 - only this command needs it

    dev_defaults.fill_missing()
    try:
        settings = load_settings()
    except SettingsError as exc:
        return _fail(str(exc))
    if not Path(dump).is_file():
        return _fail(f"Dump not found: {dump}")
    key = settings.enc_key.get_secret_value() if settings.enc_key else None
    try:
        with psycopg.connect(
            settings.db_dsn.get_secret_value(), application_name="rakub-legacy-import", connect_timeout=10
        ) as conn:
            report = importer.run(conn, Path(dump), Path(out), commit, key)
    except importer.Skip as exc:
        return _fail(str(exc))
    except psycopg.Error as exc:
        message = (exc.diag.message_primary if exc.diag else None) or type(exc).__name__
        return _fail(f"Database error: {message}")
    print("COMMITTED" if commit else "DRY RUN - nothing was saved")
    for name, n in sorted(report.loaded.items()):
        print(f"  {name:40} {n:>7}")
    print(f"  {'problems reported':40} {len(report.problems):>7}")
    print(f"Reports written to {Path(out).resolve()}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python -m app.cli", description="RAKUB HR Payroll admin tasks")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser(
        "set-superadmin-password", help="set the first superadmin password (first-time setup)"
    )
    legacy = commands.add_parser(
        "legacy-import", help="load the old HR system's dump (dry run unless --commit)"
    )
    legacy.add_argument("--dump", required=True, help="path of the old system's .sql dump")
    legacy.add_argument("--out", required=True, help="folder for the problem reports")
    legacy.add_argument("--commit", action="store_true", help="save the data (default: dry run)")
    args = parser.parse_args(argv)
    if args.command == "set-superadmin-password":
        return set_superadmin_password()
    if args.command == "legacy-import":
        return legacy_import(args.dump, args.out, args.commit)
    return 2


if __name__ == "__main__":
    sys.exit(main())
