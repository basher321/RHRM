"""What each scheduled job does (spec 42 B). Each function runs inside the job's own
transaction, with app.user_id = svc_scheduler, and returns a short result (counts) that
hr.job_finish stores. Raising JobFailed records 'failed' with its result kept.

The date a job is given ('as_of') is the run date in Asia/Dhaka; jobs that work on an
earlier period derive it (attendance: the day before; monthly jobs: the previous month).
"""

import datetime as dt
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import psycopg
from psycopg import AsyncConnection

from app.config import OpsSettings
from app.db import fetch_all, fetch_val, long_statement


class JobFailed(Exception):  # noqa: N818 - reads as "the job failed"
    """The job ran but its outcome is a failure; result is still recorded."""

    def __init__(self, message: str, result: dict[str, Any] | None = None) -> None:
        super().__init__(message)
        self.result = result


@dataclass
class JobContext:
    conn: AsyncConnection[Any]
    as_of: dt.date
    file_store: Path | None = None
    ops: OpsSettings | None = None
    extra: dict[str, Any] = field(default_factory=dict)


JobFunc = Callable[[JobContext], Awaitable[dict[str, Any]]]


def first_of_month(day: dt.date) -> dt.date:
    return day.replace(day=1)


def previous_month(day: dt.date) -> dt.date:
    return (first_of_month(day) - dt.timedelta(days=1)).replace(day=1)


async def refresh_current(ctx: JobContext) -> dict[str, Any]:
    await long_statement(ctx.conn)
    rows = await fetch_val(ctx.conn, "SELECT hr.refresh_employee_current(%s)", (ctx.as_of,))
    return {"as_of": ctx.as_of.isoformat(), "rows": rows}


async def prl_retirement(ctx: JobContext) -> dict[str, Any]:
    await long_statement(ctx.conn)
    rows = await fetch_all(
        ctx.conn,
        "SELECT action, count(*) AS n FROM hr.apply_prl_and_retirement(%s) GROUP BY action ORDER BY action",
        (ctx.as_of,),
    )
    return {"as_of": ctx.as_of.isoformat(), "actions": {r["action"]: r["n"] for r in rows}}


async def attendance(ctx: JobContext) -> dict[str, Any]:
    await long_statement(ctx.conn)
    day = ctx.as_of - dt.timedelta(days=1)
    rows = await fetch_val(ctx.conn, "SELECT hr.process_attendance(%s, NULL)", (day,))
    return {"date": day.isoformat(), "rows": rows}


async def health(ctx: JobContext) -> dict[str, Any]:
    """hr.database_health() is owner-only, so it runs on its own connection as rakub_owner
    (RAKUB_BACKUP_DB_DSN, password from pgpass). Any failed check fails the job."""
    dsn = ctx.ops.backup_db_dsn if ctx.ops else None
    if dsn is None:
        raise JobFailed("RAKUB_BACKUP_DB_DSN is not set (the health check runs as rakub_owner)")
    async with await psycopg.AsyncConnection.connect(
        dsn.get_secret_value(), application_name="rakub-jobs-health", connect_timeout=10, autocommit=True
    ) as owner:
        async with owner.cursor() as cur:
            await cur.execute("SELECT check_name, ok, detail FROM hr.database_health()")
            checks = await cur.fetchall()
    failed = [{"check": name, "detail": detail} for name, ok, detail in checks if not ok]
    result: dict[str, Any] = {"checks": len(checks), "failed": failed}
    if failed:
        raise JobFailed(
            f"{len(failed)} health check(s) failed: " + ", ".join(f["check"] for f in failed), result
        )
    return result


async def cleanup(ctx: JobContext) -> dict[str, Any]:
    """Removes expired report files from the file store and clears their storage_key, then
    ends stale sessions. A file that is already gone still has its key cleared."""
    from app.reporting.runner import report_path  # the report module is heavy; load on use

    removed = missing = 0
    for row in await fetch_all(ctx.conn, "SELECT run_id, storage_key FROM hr.expired_report_files()"):
        path = report_path(ctx.file_store, row["storage_key"])
        if path is None:
            missing += 1
        elif path.is_file():
            path.unlink()
            removed += 1
        else:
            missing += 1
        await ctx.conn.execute("SELECT hr.mark_report_file_removed(%s)", (row["run_id"],))
    sessions = await fetch_val(ctx.conn, "SELECT hr.end_stale_sessions()")
    return {"files_removed": removed, "files_missing": missing, "sessions_ended": sessions}


async def leave_accrual(ctx: JobContext) -> dict[str, Any]:
    await long_statement(ctx.conn)
    month = previous_month(ctx.as_of)
    rows = await fetch_val(ctx.conn, "SELECT count(*) FROM hr.run_leave_accrual(%s)", (month,))
    return {"month": month.isoformat(), "credits": rows}


async def welfare_monthly(ctx: JobContext) -> dict[str, Any]:
    month = first_of_month(ctx.as_of)
    rows = await fetch_val(ctx.conn, "SELECT hr.generate_welfare_monthly(%s)", (month,))
    return {"month": month.isoformat(), "payments": rows}


async def loan_interest(ctx: JobContext) -> dict[str, Any]:
    await long_statement(ctx.conn)
    month = previous_month(ctx.as_of)
    rows = await fetch_val(ctx.conn, "SELECT hr.post_loan_interest(%s)", (month,))
    return {"month": month.isoformat(), "entries": rows}


async def casual_year(ctx: JobContext) -> dict[str, Any]:
    await long_statement(ctx.conn)
    year = ctx.as_of.year
    rows = await fetch_val(ctx.conn, "SELECT count(*) FROM hr.run_casual_leave_year(%s::smallint)", (year,))
    return {"year": year, "employees": rows}


async def archive(ctx: JobContext) -> dict[str, Any]:
    await long_statement(ctx.conn)
    rows = await fetch_all(
        ctx.conn, "SELECT table_name, rows_moved FROM archive.run_archive(%s)", (ctx.as_of,)
    )
    return {"as_of": ctx.as_of.isoformat(), "moved": {r["table_name"]: r["rows_moved"] for r in rows}}
