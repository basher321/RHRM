"""Command-line tasks for administrators.

    python -m app.cli set-superadmin-password

set-superadmin-password: first-time setup. Asks twice for the password (hidden input),
checks it against the password policy (password_min_length from hr.system_parameters),
hashes it with argon2id and calls hr.bootstrap_superadmin over a normal rakub_app
connection (RAKUB_DB_DSN). Works only once: afterwards the database answers 'already
initialised'. The password is never printed, logged or stored in plain form.
"""

import argparse
import getpass
import sys
import uuid

import psycopg

from app.config import SettingsError, load_settings
from app.security import passwords

SUPERADMIN = "superadmin"


def _fail(message: str) -> int:
    print(message, file=sys.stderr)
    return 1


def set_superadmin_password() -> int:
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


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="python -m app.cli", description="RAKUB HR Payroll admin tasks")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser(
        "set-superadmin-password", help="set the first superadmin password (first-time setup)"
    )
    args = parser.parse_args(argv)
    if args.command == "set-superadmin-password":
        return set_superadmin_password()
    return 2


if __name__ == "__main__":
    sys.exit(main())
