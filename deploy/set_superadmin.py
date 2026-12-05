"""Sets the first superadmin password without a prompt (spec 48, Railway setup).

The non-interactive form of "python -m app.cli set-superadmin-password": the password
comes from RAKUB_SUPERADMIN_PASSWORD, the connection from RAKUB_SETUP_APP_DSN (rakub_app,
password in PGPASSWORD). Checks the password rules, hashes with argon2id and calls
hr.bootstrap_superadmin. When superadmin already has a password nothing changes and the
script exits 0. The password is never printed.
"""

import os
import sys
import uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "backend"))

import psycopg  # noqa: E402

from app.security import passwords  # noqa: E402

SUPERADMIN = "superadmin"


def main() -> int:
    password = os.environ.get("RAKUB_SUPERADMIN_PASSWORD", "")
    dsn = os.environ.get("RAKUB_SETUP_APP_DSN", "")
    if not password or not dsn:
        print("RAKUB_SUPERADMIN_PASSWORD or RAKUB_SETUP_APP_DSN missing - skipped.")
        return 0
    passwords.configure(3, 65536, 2)  # the defaults of app.config.Settings
    try:
        with psycopg.connect(dsn, application_name="rakub-setup", connect_timeout=10) as conn:
            with conn.transaction():
                row = conn.execute("SELECT hr.param('password_min_length')::int").fetchone()
            min_length = int(row[0]) if row else 10
            problems = passwords.check_policy(password, SUPERADMIN, min_length)
            if problems:
                lines = [f"  - it {passwords.describe(p, min_length)}" for p in problems]
                print("RAKUB_SUPERADMIN_PASSWORD breaks the password rules:\n" + "\n".join(lines))
                return 1
            with conn.transaction():
                conn.execute(
                    "SELECT set_config('app.request_id', %s, true),"
                    " set_config('app.client_ip', 'setup', true)",
                    (str(uuid.uuid4()),),
                )
                conn.execute("SELECT hr.bootstrap_superadmin(%s)", (passwords.hash_password(password),))
    except psycopg.Error as exc:
        message = (exc.diag.message_primary if exc.diag else None) or type(exc).__name__
        if "already initialised" in message:
            print("superadmin already has a password - nothing changed.")
            return 0
        print(f"Database error: {message}")
        return 1
    print("superadmin password set - sign in and change it.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
