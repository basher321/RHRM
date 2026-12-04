"""Development-only values for required settings that are missing.

Used by create_app() and the CLI when they build their own settings, so that
"uvicorn app.main:create_app --factory --reload" and "python -m app.cli ..." start on a
developer machine without any .env entries. For each required setting missing from both
the process environment and the project .env files, a value is set in os.environ for
this process (and the processes it starts) only. Nothing is written to any file and no
value is printed.

  RAKUB_DB_DSN           rakub_app on the local rakub_hr_dev (password from pgpass.conf)
  RAKUB_SESSION_SECRET   random; a new one each time the server process starts, so a
                         code reload or restart ends every open session
  RAKUB_FILE_STORE_DIR   D:\\RHRM_files (created if missing)

Never applies when RAKUB_ENV is 'production' or 'test'. RAKUB_ENC_KEY is never invented.
"""

import os
import secrets
import sys
from pathlib import Path

from dotenv import dotenv_values

from app.config import ENV_FILES, ENV_PREFIX

DEV_DSN = "postgresql://rakub_app@localhost:5432/rakub_hr_dev"
DEV_FILE_STORE = Path("D:/RHRM_files")


def _configured() -> dict[str, str]:
    """Non-empty RAKUB_* settings from the .env files and the environment (environment
    wins), upper-cased names. Used only to see which names are set and RAKUB_ENV."""
    found: dict[str, str] = {}
    for path in ENV_FILES:
        if path.is_file():
            for key, value in dotenv_values(path).items():
                if value and key.upper().startswith(ENV_PREFIX):
                    found[key.upper()] = value
    for key, value in os.environ.items():
        if value and key.upper().startswith(ENV_PREFIX):
            found[key.upper()] = value
    return found


def fill_missing() -> bool:
    """Sets development values for missing required settings. Returns True when it set
    anything; False when nothing was missing or the environment is not development."""
    have = _configured()
    if have.get("RAKUB_ENV", "development").lower() != "development":
        return False
    supplied: list[str] = []
    if "RAKUB_DB_DSN" not in have:
        os.environ["RAKUB_DB_DSN"] = DEV_DSN
        supplied.append("RAKUB_DB_DSN (local rakub_hr_dev as rakub_app)")
    if "RAKUB_SESSION_SECRET" not in have:
        os.environ["RAKUB_SESSION_SECRET"] = secrets.token_urlsafe(48)
        supplied.append("RAKUB_SESSION_SECRET (random for this process)")
    if "RAKUB_FILE_STORE_DIR" not in have:
        DEV_FILE_STORE.mkdir(parents=True, exist_ok=True)
        os.environ["RAKUB_FILE_STORE_DIR"] = str(DEV_FILE_STORE)
        supplied.append(f"RAKUB_FILE_STORE_DIR ({DEV_FILE_STORE})")
    if not supplied:
        return False
    print(
        "DEVELOPMENT: values used for this process only (not saved): " + "; ".join(supplied),
        file=sys.stderr,
    )
    if "RAKUB_ENC_KEY" not in have:
        print(
            "DEVELOPMENT: RAKUB_ENC_KEY is not set, so NID / E-TIN cannot be stored or shown.",
            file=sys.stderr,
        )
    return True
