"""Runs one job: lock, enabled check, hr.job_start, the work as svc_scheduler, hr.job_finish.

The connection comes from `connect` (an async context manager factory). The command line
opens a fresh autocommit connection; the API uses the application pool; tests pass their
rolled-back test connection, where each transaction below becomes a savepoint.

Three transactions, so the run is visible as 'running' while it works and its outcome is
recorded even when the work fails and is rolled back:
  1. as the starter (svc_scheduler, or the administrator for a manual run): enabled check
     and hr.job_start;
  2. as svc_scheduler: the work;
  3. as svc_scheduler: hr.job_finish.
The advisory lock is a session lock on the same connection, held across all three and
released at the end (it also ends with the connection if the process dies).
"""

import datetime as dt
import logging
import uuid
from collections.abc import Callable
from contextlib import AbstractAsyncContextManager
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Literal

from psycopg import AsyncConnection
from psycopg.types.json import Jsonb

from app.config import OpsSettings
from app.db import fetch_val
from app.jobs.definitions import JobContext, JobFailed
from app.jobs.registry import JOBS, JobDef
from app.logging_setup import DHAKA

log = logging.getLogger("rakub.jobs")

LOCK_CLASS = 420042  # first key of pg_try_advisory_lock(int, int); the second is hashtext(job_code)
SERVICE_USER = "svc_scheduler"
ERROR_MAX = 300
# A job without a job_enabled_<code> parameter is enabled.
_ENABLED = (
    "SELECT CASE WHEN EXISTS (SELECT 1 FROM hr.system_parameters WHERE param_key = %s)"
    " THEN hr.param(%s, %s) = 'true' ELSE true END"
)

Status = Literal["ok", "failed", "skipped"]
Connect = Callable[[], AbstractAsyncContextManager[AsyncConnection[Any]]]


@dataclass(frozen=True, slots=True)
class JobOutcome:
    job_code: str
    run_id: int
    status: Status
    result: dict[str, Any] | None = None
    error: str | None = None

    @property
    def exit_code(self) -> int:
        return 1 if self.status == "failed" else 0


def today_dhaka() -> dt.date:
    return dt.datetime.now(DHAKA).date()


def short_error(exc: BaseException) -> str:
    text = str(exc).strip().splitlines()[0] if str(exc).strip() else ""
    return f"{type(exc).__name__}: {text}"[:ERROR_MAX] if text else type(exc).__name__


async def _context(conn: AsyncConnection[Any], user_id: uuid.UUID, request_id: str) -> None:
    await conn.execute(
        "SELECT set_config('app.user_id', %s, true), set_config('app.client_ip', 'scheduler', true),"
        " set_config('app.request_id', %s, true)",
        (str(user_id), request_id),
    )


async def service_user_id(conn: AsyncConnection[Any]) -> uuid.UUID:
    user_id = await fetch_val(conn, "SELECT user_id FROM hr.get_login_user(%s)", (SERVICE_USER,))
    if user_id is None:
        raise RuntimeError("svc_scheduler not found (run db/seed/031_ops.sql)")
    return user_id


async def run_job(
    job: str | JobDef,
    connect: Connect,
    *,
    as_of: dt.date | None = None,
    triggered_by: Literal["schedule", "manual"] = "schedule",
    user_id: uuid.UUID | None = None,
    file_store: Path | None = None,
    ops: OpsSettings | None = None,
) -> JobOutcome:
    definition = JOBS[job] if isinstance(job, str) else job
    code = definition.code
    day = as_of or today_dhaka()
    request_id = f"job-{code}-{uuid.uuid4()}"

    async with connect() as conn:
        locked = await fetch_val(conn, "SELECT pg_try_advisory_lock(%s, hashtext(%s))", (LOCK_CLASS, code))
        try:
            async with conn.transaction():
                svc = await service_user_id(conn)
                await _context(conn, user_id or svc, request_id)
                skip_reason: str | None = None
                if not locked:
                    skip_reason = "already running"
                elif not await fetch_val(conn, _ENABLED, (f"job_enabled_{code}",) * 2 + (day,)):
                    skip_reason = "disabled"
                run_id: int = await fetch_val(
                    conn,
                    "SELECT hr.job_start(%s, %s, %s)",
                    (code, triggered_by, "skipped" if skip_reason else "running"),
                )
            if skip_reason:
                log.info("job skipped", extra={"request_id": request_id, "error_code": skip_reason})
                return JobOutcome(code, run_id, "skipped", {"reason": skip_reason})

            status: Status = "ok"
            result: dict[str, Any] | None = None
            error: str | None = None
            try:
                async with conn.transaction():
                    await _context(conn, svc, request_id)
                    ctx = JobContext(conn=conn, as_of=day, file_store=file_store, ops=ops)
                    result = await definition.func(ctx)
            except JobFailed as exc:
                status, result, error = "failed", exc.result, str(exc)[:ERROR_MAX]
            except Exception as exc:  # recorded and reported; the work was rolled back
                status, error = "failed", short_error(exc)
                log.exception("job failed", extra={"request_id": request_id})

            async with conn.transaction():
                await _context(conn, svc, request_id)
                await conn.execute(
                    "SELECT hr.job_finish(%s, %s, %s, %s)",
                    (run_id, status, Jsonb(result) if result is not None else None, error),
                )
            log.info(
                f"job {code} {status}", extra={"request_id": request_id, "error_code": error and "job_failed"}
            )
            return JobOutcome(code, run_id, status, result, error)
        finally:
            if locked:
                await conn.execute("SELECT pg_advisory_unlock(%s, hashtext(%s))", (LOCK_CLASS, code))
