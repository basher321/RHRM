"""python -m app.jobs <job_code> [--date YYYY-MM-DD] [--manual] | --list

Connects as rakub_app (RAKUB_DB_DSN) and runs the job as svc_scheduler. Exit code 0 when
the job finished ok or was skipped, 1 when it failed, 2 on a usage or setup error.
"""

import argparse
import asyncio
import datetime as dt
import json
import sys
from collections.abc import AsyncIterator
from contextlib import asynccontextmanager
from typing import Any

import psycopg

from app import dev_defaults
from app.config import SettingsError, load_ops_settings, load_settings
from app.jobs.registry import JOBS
from app.jobs.runner import run_job
from app.logging_setup import setup_logging


def _parse(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="python -m app.jobs", description="Run a scheduled job now.")
    parser.add_argument("job_code", nargs="?", choices=sorted(JOBS), help="the job to run")
    parser.add_argument("--date", type=dt.date.fromisoformat, help="run date (default: today, Asia/Dhaka)")
    parser.add_argument("--manual", action="store_true", help="record the run as manual")
    parser.add_argument("--list", action="store_true", help="list the jobs and their schedules")
    args = parser.parse_args(argv)
    if not args.list and not args.job_code:
        parser.error("a job_code or --list is required")
    return args


async def _main(args: argparse.Namespace) -> int:
    dev_defaults.fill_missing()
    try:
        settings = load_settings()
        ops = load_ops_settings()
    except SettingsError as exc:
        print(str(exc), file=sys.stderr)
        return 2
    setup_logging(settings.log_level, settings.log_dir, settings.log_keep_days)

    @asynccontextmanager
    async def connect() -> AsyncIterator[psycopg.AsyncConnection[Any]]:
        conn = await psycopg.AsyncConnection.connect(
            settings.db_dsn.get_secret_value(),
            application_name=f"rakub-job-{args.job_code}",
            connect_timeout=10,
            autocommit=True,
            prepare_threshold=None,
            options="-c TimeZone=Asia/Dhaka",
        )
        async with conn:
            yield conn

    outcome = await run_job(
        args.job_code,
        connect,
        as_of=args.date,
        triggered_by="manual" if args.manual else "schedule",
        file_store=settings.file_store_dir,
        ops=ops,
    )
    print(
        json.dumps(
            {
                "job": outcome.job_code,
                "run_id": outcome.run_id,
                "status": outcome.status,
                "result": outcome.result,
                "error": outcome.error,
            },
            default=str,
        )
    )
    return outcome.exit_code


def main(argv: list[str] | None = None) -> int:
    args = _parse(sys.argv[1:] if argv is None else argv)
    if args.list:
        for job in JOBS.values():
            print(f"{job.code:16} {job.schedule.describe():22} {job.title}")
        return 0
    if sys.platform == "win32":  # psycopg's async driver needs the selector loop on Windows
        asyncio.set_event_loop_policy(asyncio.WindowsSelectorEventLoopPolicy())
    try:
        return asyncio.run(_main(args))
    except psycopg.OperationalError as exc:
        print(f"Database connection failed: {str(exc).splitlines()[0] if str(exc) else ''}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
