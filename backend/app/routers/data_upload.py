"""Data upload (Settings > Data Upload): the staff already serving, from a CSV or Excel
file. commit=false (default) checks every row and changes nothing; commit=true imports all
rows or none, or files an approval request when a rule asks for one.

Old HR system database (spec 45, app.legacy): the MariaDB dump is uploaded once and checked
(dry run, nothing saved); the same file is then imported. Both run in the background:
POST /admin/legacy-import                    upload the dump and start the check
GET  /admin/legacy-import/{job_id}           state, counts loaded, problem summary
POST /admin/legacy-import/{job_id}/commit    import the checked file (saves the data)
GET  /admin/legacy-import/{job_id}/files/{name}  a problem report (CSV)
All need employee_records create and organisation create (it adds employees and offices).
"""

import uuid
from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends, Request, UploadFile
from fastapi.responses import FileResponse, JSONResponse

from app.approvals import respond, run_or_request
from app.context import CtxDep
from app.db import fetch_val
from app.errors import AppError
from app.files import download_headers
from app.importing import read_table, rows_to_args
from app.legacy.jobs import DUMP_NAME, MAX_DUMP_BYTES, REPORT_FILES, Busy, Job, LegacyJobs
from app.schemas.common import ImportArgs
from app.security.deps import AuthContext, require
from app.services import employee_import

router = APIRouter(prefix="/api/v1", tags=["data upload"])

Create = Annotated[AuthContext, Depends(require("employee_records", "create"))]


@router.post("/admin/employees/import", response_model=None)
async def import_employees(auth: Create, file: UploadFile, commit: bool = False) -> JSONResponse:
    """Columns: see employee_import.EMPLOYEE_CSV_COLUMNS (header row required)."""
    rows = await read_table(file, employee_import.EMPLOYEE_CSV_COLUMNS)
    if not commit:
        return respond(await employee_import.import_employees(auth.conn, rows, commit=False))
    return await run_or_request(
        auth, "employee_records", "create", "employees.import", ImportArgs(rows=rows_to_args(rows))
    )


# --- Old HR system database -------------------------------------------------------------


def _jobs(request: Request) -> LegacyJobs:
    jobs: LegacyJobs | None = getattr(request.app.state, "legacy_jobs", None)
    if jobs is None:
        jobs = LegacyJobs(request.app.state.settings, request.app.state.file_store)
        request.app.state.legacy_jobs = jobs
    return jobs


async def _legacy_allowed(auth: Create) -> AuthContext:
    if not await fetch_val(auth.conn, "SELECT hr.has_permission('organisation', 'create')"):
        raise AppError(
            403,
            "forbidden",
            "You do not have 'create' permission on 'organisation'.",
            {"resource": "organisation", "action": "create"},
        )
    return auth


Legacy = Annotated[AuthContext, Depends(_legacy_allowed)]


def _job(request: Request, job_id: uuid.UUID, auth: AuthContext) -> Job:
    job = _jobs(request).jobs.get(str(job_id))
    if job is None or job.user_id != str(auth.user_id):
        raise AppError(404, "not_found", "No such upload. After a server restart, upload the file again.")
    return job


@router.post("/admin/legacy-import", status_code=202)
async def legacy_upload(request: Request, auth: Legacy, ctx: CtxDep, file: UploadFile) -> dict[str, Any]:
    jobs = _jobs(request)
    if jobs.running():
        raise AppError(409, "busy", "Another check or import is running. Wait until it ends.")
    job = jobs.new_job(str(auth.user_id), ctx.client_ip or "legacy-import", file.filename or DUMP_NAME)
    size = 0
    with open(job.folder / DUMP_NAME, "wb") as f:
        while chunk := await file.read(1024 * 1024):
            size += len(chunk)
            if size > MAX_DUMP_BYTES:
                f.close()
                (job.folder / DUMP_NAME).unlink(missing_ok=True)
                job.state, job.error = "failed", "too large"
                raise AppError(
                    413,
                    "too_large",
                    f"The file is larger than {MAX_DUMP_BYTES:,} bytes.",
                    {"max_bytes": MAX_DUMP_BYTES},
                )
            f.write(chunk)
    job.size = size
    try:
        jobs.start(job, commit=False)
    except Busy:
        raise AppError(409, "busy", "Another check or import is running. Wait until it ends.") from None
    return job.out()


@router.get("/admin/legacy-import/{job_id}")
async def legacy_state(request: Request, job_id: uuid.UUID, auth: Legacy) -> dict[str, Any]:
    return _job(request, job_id, auth).out()


@router.post("/admin/legacy-import/{job_id}/commit", status_code=202)
async def legacy_commit(request: Request, job_id: uuid.UUID, auth: Legacy) -> dict[str, Any]:
    job = _job(request, job_id, auth)
    if job.state != "checked":
        raise AppError(409, "not_checked", "Only a file whose check has finished can be imported.")
    try:
        _jobs(request).start(job, commit=True)
    except Busy:
        raise AppError(409, "busy", "Another check or import is running. Wait until it ends.") from None
    return job.out()


@router.get("/admin/legacy-import/{job_id}/files/{name}", response_model=None)
async def legacy_report(
    request: Request,
    job_id: uuid.UUID,
    name: Literal["legacy_import_problems.csv", "legacy_unmapped_fields.csv"],
    auth: Legacy,
) -> FileResponse:
    job = _job(request, job_id, auth)
    path = job.folder / name
    if name not in REPORT_FILES or not path.is_file():
        raise AppError(404, "not_found", "The report is not ready yet.")
    return FileResponse(path, media_type="text/csv; charset=utf-8", headers=download_headers(name))
