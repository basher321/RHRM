"""python -m app.backup run [--kind daily|weekly|monthly|manual]
   python -m app.backup verify [--latest | --id N]

Without --kind, run picks the kind for today (1st of the month -> monthly, Sunday ->
weekly, otherwise daily). Exit code 0 on success, 1 on a failed backup or verification,
2 on a setup error.
"""

import argparse
import datetime as dt
import json
import sys

from app.backup import KINDS, PgBackupLog, scheduled_kind
from app.backup.dump import BackupError, run_backup
from app.backup.verify import verify_backup
from app.config import SettingsError, load_ops_settings
from app.logging_setup import DHAKA, setup_logging


def _parse(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="python -m app.backup")
    sub = parser.add_subparsers(dest="command", required=True)
    run = sub.add_parser("run", help="back up the database and the file store")
    run.add_argument("--kind", choices=KINDS)
    verify = sub.add_parser("verify", help="verify a backup")
    which = verify.add_mutually_exclusive_group()
    which.add_argument("--latest", action="store_true", help="the latest successful backup (default)")
    which.add_argument("--id", type=int, help="a backup run id")
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = _parse(sys.argv[1:] if argv is None else argv)
    try:
        ops = load_ops_settings()
    except SettingsError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    setup_logging("INFO")
    if ops.backup_db_dsn is None or ops.backup_dir is None:
        print(
            "RAKUB_BACKUP_DIR and RAKUB_BACKUP_DB_DSN must be set (see docs/BACKUP_RESTORE.md).",
            file=sys.stderr,
        )
        return 2
    backup_log = PgBackupLog(ops.backup_db_dsn.get_secret_value())
    try:
        if args.command == "run":
            kind = args.kind or scheduled_kind(dt.datetime.now(DHAKA).date())
            result = run_backup(ops, backup_log, kind)
            print(
                json.dumps(
                    {
                        "run_id": result.run_id,
                        "status": result.status,
                        "dump_file": str(result.dump_file),
                        "files_copied": result.files_copied,
                        "removed": [str(p) for p in result.removed],
                        "error": result.error,
                    }
                )
            )
            return 0 if result.status == "ok" else 1
        checked = verify_backup(ops, backup_log, args.id)
        print(
            json.dumps(
                {"run_id": checked.run_id, "verify_status": checked.status, "problems": checked.problems}
            )
        )
        return 0 if checked.status == "ok" else 1
    except BackupError as exc:
        print(str(exc), file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
