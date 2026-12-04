"""Report Centre (spec 41 B, E, H): the catalogue, screen runs, queued file runs and their
downloads and e-mail, and the bank salary file.

Screen runs answer at once (and are logged); file runs answer 202 {run_id} and are produced
by the background runner as the requesting user. Files can be downloaded by the user who ran
them until they expire."""

import uuid
from pathlib import Path
from typing import Any

from fastapi import APIRouter, BackgroundTasks, Request
from fastapi.responses import FileResponse, JSONResponse
from psycopg.types.json import Jsonb

from app.db import fetch_all, fetch_one, fetch_val
from app.errors import AppError
from app.files import download_headers
from app.reporting import bank_file, mailer
from app.reporting import runner as rr
from app.reporting.stamp import Stamp, run_no
from app.routers.employees import EncKeyDep
from app.schemas.reports import EmailIn, RunIn
from app.security.deps import CurrentUserDep

router = APIRouter(prefix="/api/v1", tags=["reports"])

_RUN_COLS = (
    "SELECT r.id, r.report_code, r.saved_report_id, r.template_code,"
    " r.record_id, r.parameters, r.output_format,"
    " r.status, r.error_text, r.size_bytes, r.mime_type, r.row_count, r.run_at, r.finished_at, r.expires_at,"
    " r.user_id, coalesce(c.name_en, t.name_en, s.name) AS title"
    " FROM hr.report_runs r LEFT JOIN hr.report_catalogue c ON c.report_code = r.report_code"
    " LEFT JOIN hr.letter_templates t ON t.template_code = r.template_code"
    " LEFT JOIN hr.saved_reports s ON s.id = r.saved_report_id"
)


def reports_runner(request: Request) -> rr.ReportRunner:
    return request.app.state.reports


@router.get("/reports/catalogue")
async def catalogue(auth: CurrentUserDep) -> list[dict[str, Any]]:
    """Active reports the user may run, grouped by module."""
    rows = await fetch_all(
        auth.conn,
        "SELECT report_code, name_en, spec_ref, module_code, parameters,"
        " output_formats, is_document, sort_order"
        " FROM hr.report_catalogue WHERE is_active AND hr.can_run_report(report_code)"
        " ORDER BY module_code NULLS LAST, sort_order, report_code",
    )
    groups: dict[str, list[dict[str, Any]]] = {}
    for r in rows:
        groups.setdefault(r["module_code"] or "", []).append(r)
    return [{"module_code": k or None, "reports": v} for k, v in groups.items()]


@router.get("/reports/{report_code}")
async def definition(report_code: str, auth: CurrentUserDep) -> dict[str, Any]:
    cat = await rr.catalogue_row(auth.conn, report_code)
    return {
        k: cat[k]
        for k in (
            "report_code",
            "name_en",
            "spec_ref",
            "module_code",
            "parameters",
            "output_formats",
            "is_document",
            "column_labels",
        )
    }


@router.post("/reports/{report_code}/run", response_model=None)
async def run_report(
    report_code: str, body: RunIn, request: Request, background: BackgroundTasks, auth: CurrentUserDep
) -> Any:
    conn = auth.conn
    cat = await rr.catalogue_row(conn, report_code)
    params = rr.validate_params(list(cat["parameters"] or []), body.params)
    if body.format == "screen":
        total = await rr.report_count(conn, cat, params)
        names, rows = await rr.report_rows(
            conn, cat, params, body.page_size, (body.page - 1) * body.page_size
        )
        logged = await fetch_one(
            conn,
            "SELECT * FROM hr.log_report_run(%s, NULL, %s, 'screen', %s)",
            (report_code, Jsonb(params), total),
        )
        return {
            "run_id": logged["run_id"] if logged else None,
            "columns": [
                {"name": n, "label": label}
                for n, label in rr.columns_with_labels(names, cat["column_labels"])
            ],
            "rows": rows,
            "page": body.page,
            "page_size": body.page_size,
            "total": total,
        }
    if body.format not in cat["output_formats"] and body.format != "csv":
        raise AppError(422, "invalid_format", f"Report '{report_code}' is not produced as {body.format}.")
    to = await _recipients(request, conn, body.email_to)
    run_id = await rr.queue(conn, report_code=report_code, params=params, fmt=body.format)
    job = rr.Job(
        run_id,
        auth.user_id,
        body.format,
        str(cat["name_en"]),
        "report",
        params=params,
        report_code=report_code,
        email_to=to,
    )
    background.add_task(reports_runner(request).submit, job)
    return JSONResponse({"run_id": str(run_id), "status": "queued"}, status_code=202)


async def _recipients(request: Request, conn: Any, to: list[str] | None) -> list[str]:
    if not to:
        return []
    mailer.configured(request.app.state.settings)
    return await mailer.check_recipients(conn, to)


@router.get("/report-runs")
async def my_runs(auth: CurrentUserDep, limit: int = 100) -> dict[str, Any]:
    """The signed-in user's own runs, newest first."""
    rows = await fetch_all(
        auth.conn,
        _RUN_COLS + " WHERE r.user_id = hr.current_user_id() ORDER BY r.run_at DESC LIMIT %s",
        (max(1, min(limit, 500)),),
    )
    return {"items": rows}


async def _run(conn: Any, run_id: uuid.UUID) -> dict[str, Any]:
    row = await fetch_one(conn, _RUN_COLS + " WHERE r.id = %s", (run_id,))
    if row is None:
        raise AppError(404, "not_found", "The report run was not found.")
    return row


@router.get("/report-runs/{run_id}")
async def run_status(run_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    """Own runs, or any run with audit_trail view (row-level security)."""
    return await _run(auth.conn, run_id)


async def _own_file(request: Request, conn: Any, run_id: uuid.UUID) -> tuple[dict[str, Any], Path]:
    run = await _run(conn, run_id)
    me = await fetch_val(conn, "SELECT hr.current_user_id()")
    if str(run["user_id"]) != str(me):
        raise AppError(404, "not_found", "The report run was not found.")
    if run["status"] != "done":
        raise AppError(409, "not_ready", f"The report is {run['status']}.", {"status": run["status"]})
    expired = await fetch_val(conn, "SELECT %s::timestamptz < clock_timestamp()", (run["expires_at"],))
    if run["expires_at"] is None or expired:
        raise AppError(410, "expired", "The file has expired; run the report again.")
    key = await fetch_val(conn, "SELECT storage_key FROM hr.report_runs WHERE id = %s", (run_id,))
    path = rr.report_path(request.app.state.file_store, key)
    if path is None or not path.exists():
        raise AppError(410, "expired", "The file is no longer available; run the report again.")
    return run, path


@router.get("/report-runs/{run_id}/file", response_model=None)
async def download(run_id: uuid.UUID, request: Request, auth: CurrentUserDep) -> FileResponse:
    run, path = await _own_file(request, auth.conn, run_id)
    name = rr.file_name(str(run["title"] or "report"), run["output_format"])
    return FileResponse(path, media_type=run["mime_type"], headers=download_headers(name))


@router.post("/report-runs/{run_id}/email")
async def email(run_id: uuid.UUID, body: EmailIn, request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    settings = request.app.state.settings
    mailer.configured(settings)
    to = await mailer.check_recipients(auth.conn, body.to)
    run, path = await _own_file(request, auth.conn, run_id)
    title = str(run["title"] or "Report")
    await mailer.send_file(
        settings,
        to,
        body.subject or title,
        body.message or title,
        rr.file_name(title, run["output_format"]),
        str(run["mime_type"]).split(";")[0],
        path.read_bytes(),
    )
    return {"sent_to": to}


@router.post("/pay-runs/{run_id}/bank-file", status_code=201)
async def make_bank_file(run_id: uuid.UUID, request: Request, auth: EncKeyDep) -> dict[str, Any]:
    """Finalised runs; approve on payroll_runs (checked by the database function, which
    also records the reveal). The file is downloaded through /report-runs/{id}/file."""
    conn = auth.conn
    if not await fetch_val(conn, "SELECT hr.has_permission('payroll_runs', 'approve')"):
        raise AppError(
            403,
            "forbidden",
            "The bank file needs approve on payroll_runs.",
            {"resource": "payroll_runs", "action": "approve"},
        )
    pay_run = await fetch_one(conn, "SELECT run_no FROM hr.pay_runs WHERE id = %s", (run_id,))
    if pay_run is None:
        raise AppError(404, "not_found", "The pay run was not found.")
    rows = await fetch_all(conn, "SELECT * FROM hr.salary_statement_with_accounts(%s)", (run_id,))
    lines = bank_file.bank_file_rows(pay_run["run_no"], rows)
    report_run = await rr.queue(
        conn,
        report_code="bank_salary_file",
        params={"pay_run_id": str(run_id), "pay_run_no": pay_run["run_no"]},
        fmt="csv",
    )
    head = await fetch_one(
        conn,
        "SELECT u.username, u.display_name, to_char(r.run_at AT TIME ZONE"
        " 'Asia/Dhaka', 'DD-Mon-YYYY HH24:MI') AS at"
        " FROM hr.report_runs r JOIN hr.app_users u ON u.id = r.user_id WHERE r.id = %s",
        (report_run,),
    )
    assert head is not None  # noqa: S101
    stamp = Stamp(head["username"], head["display_name"], head["at"], run_no(report_run))
    content = bank_file.to_csv(f"Bank salary file, pay run {pay_run['run_no']}. {stamp.text()}", lines)
    runner: rr.ReportRunner = reports_runner(request)
    job = rr.Job(report_run, auth.user_id, "csv", "Bank salary file", "report")
    key = runner._write(job, content)  # noqa: SLF001 - same store layout as the runner
    await conn.execute("UPDATE hr.report_runs SET status = 'running' WHERE id = %s", (report_run,))
    await conn.execute(
        "UPDATE hr.report_runs SET status = 'done', storage_key = %s, mime_type = %s, size_bytes = %s,"
        " finished_at = clock_timestamp(),"
        " expires_at = clock_timestamp() + make_interval(days => hr.param('report_file_retention_days')::int)"
        " WHERE id = %s",
        (key, rr.MIME["csv"], len(content), report_run),
    )
    return {"run_id": str(report_run), "employees": len(lines)}
