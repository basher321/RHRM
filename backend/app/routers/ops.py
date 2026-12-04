"""Scheduled job and backup status for administrators: /api/v1/ops (spec 42 B, C).

GET  /ops/jobs                  job list: schedule, enabled flag, last run, next time
GET  /ops/job-runs              hr.job_runs (list pattern; fields job, status, trigger, started)
POST /ops/jobs/{job_code}/run   runs the job now, after the response (triggered_by 'manual',
                                the administrator recorded as the starter); same lock
GET  /ops/backups               hr.backup_runs (list pattern; fields kind, status, verify, started)
All need audit_trail view; starting a job needs audit_trail edit.
"""

import datetime as dt
import logging
from typing import Annotated, Any

from fastapi import APIRouter, BackgroundTasks, Body, Depends, Request
from pydantic import BaseModel, ConfigDict

from app.config import load_ops_settings
from app.db import Database, fetch_all
from app.errors import AppError
from app.jobs.registry import BACKUP_RUN, BACKUP_VERIFY, JOBS
from app.jobs.runner import run_job
from app.listing import F, ListSpec, run_list, table
from app.security.deps import AuthContext, require

router = APIRouter(prefix="/api/v1/ops", tags=["operations"])
log = logging.getLogger("rakub.ops")

OpsView = Annotated[AuthContext, Depends(require("audit_trail", "view"))]
OpsEdit = Annotated[AuthContext, Depends(require("audit_trail", "edit"))]


def _plain(row: dict[str, Any]) -> dict[str, Any]:
    return dict(row)


JOB_RUNS = ListSpec(
    source=table("hr", "job_runs"),
    fields={
        "job": F("job_code", "text", sortable=True),
        "status": F("status", "text", sortable=True),
        "trigger": F("triggered_by", "text"),
        "started": F("started_at", "date", sortable=True, timestamp=True),
    },
    text_columns=("job_code", "error_text"),
    default_sort="-started",
    row_out=_plain,
)

BACKUP_RUNS = ListSpec(
    source=table("hr", "backup_runs"),
    fields={
        "kind": F("kind", "text", sortable=True),
        "status": F("status", "text", sortable=True),
        "verify": F("verify_status", "text"),
        "started": F("started_at", "date", sortable=True, timestamp=True),
    },
    text_columns=("dump_file", "error_text"),
    default_sort="-started",
    row_out=_plain,
)

_LAST_RUNS = """
SELECT DISTINCT ON (job_code) job_code, id, status, started_at, finished_at, triggered_by, result, error_text
  FROM hr.job_runs ORDER BY job_code, started_at DESC, id DESC
"""
_ENABLED = """
SELECT k, CASE WHEN EXISTS (SELECT 1 FROM hr.system_parameters sp WHERE sp.param_key = k)
               THEN hr.param(k) = 'true' ELSE true END AS enabled
  FROM unnest(%s::text[]) AS k
"""


class RunBody(BaseModel):
    model_config = ConfigDict(extra="forbid")

    date: dt.date | None = None


@router.get("/jobs")
async def list_jobs(auth: OpsView) -> dict[str, Any]:
    now = dt.datetime.now(dt.UTC)
    last = {row["job_code"]: row for row in await fetch_all(auth.conn, _LAST_RUNS)}
    keys = [f"job_enabled_{code}" for code in JOBS]
    enabled = {row["k"]: row["enabled"] for row in await fetch_all(auth.conn, _ENABLED, (keys,))}
    items = [
        {
            "job_code": job.code,
            "title": job.title,
            "schedule": job.schedule.describe(),
            "enabled": enabled.get(f"job_enabled_{job.code}", True),
            "next_run_at": job.schedule.next_after(now).isoformat(),
            "last_run": last.get(job.code),
        }
        for job in JOBS.values()
    ]
    backup = {
        "run": {"schedule": BACKUP_RUN.describe(), "next_run_at": BACKUP_RUN.next_after(now).isoformat()},
        "verify": {
            "schedule": BACKUP_VERIFY.describe(),
            "next_run_at": BACKUP_VERIFY.next_after(now).isoformat(),
        },
    }
    return {"items": items, "backup": backup}


@router.get("/job-runs")
async def list_job_runs(request: Request, auth: OpsView) -> dict[str, Any]:
    return await run_list(auth.conn, JOB_RUNS, request.query_params)


@router.get("/backups")
async def list_backups(request: Request, auth: OpsView) -> dict[str, Any]:
    return await run_list(auth.conn, BACKUP_RUNS, request.query_params)


async def _run_in_background(
    db: Database, code: str, day: dt.date | None, user_id: Any, file_store: Any
) -> None:
    try:
        await run_job(
            code,
            db.connection,
            as_of=day,
            triggered_by="manual",
            user_id=user_id,
            file_store=file_store,
            ops=load_ops_settings(),
        )
    except Exception:  # the run row records failures; this catches setup errors only
        log.exception("manual job could not start")


@router.post("/jobs/{job_code}/run", status_code=202)
async def run_now(
    job_code: str,
    request: Request,
    background: BackgroundTasks,
    auth: OpsEdit,
    body: Annotated[RunBody | None, Body()] = None,
) -> dict[str, Any]:
    if job_code not in JOBS:
        raise AppError(404, "not_found", "No such job.", {"job_code": job_code})
    day = body.date if body else None
    background.add_task(
        _run_in_background, request.app.state.db, job_code, day, auth.user_id, request.app.state.file_store
    )
    return {"job_code": job_code, "status": "started", "date": day.isoformat() if day else None}
