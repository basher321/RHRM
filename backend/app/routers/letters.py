"""Letters and certificates (spec 41 G): queued like report files, with the letterhead and
stamp; and the self-service payslip and tax certificate PDFs (own records, produced at once,
not stored)."""

from typing import Any

from fastapi import APIRouter, BackgroundTasks, Request
from fastapi.responses import JSONResponse, Response

from app.db import fetch_one, fetch_val
from app.errors import AppError
from app.files import download_headers
from app.reporting import letters as src
from app.reporting import runner as rr
from app.reporting.stamp import ReportData, letterhead
from app.routers.reports import reports_runner
from app.schemas.reports import LetterIn
from app.security.deps import CurrentUserDep

router = APIRouter(prefix="/api/v1", tags=["letters"])


@router.post("/letters/{template_code}/generate", response_model=None)
async def generate(
    template_code: str, body: LetterIn, request: Request, background: BackgroundTasks, auth: CurrentUserDep
) -> JSONResponse:
    """{record_id, format pdf|docx, fiscal_year (tax certificate only)} -> 202 {run_id}."""
    conn = auth.conn
    tpl = await src.template(conn, template_code)
    await src.record(conn, tpl, body.record_id, body.fiscal_year)  # 404 when not visible
    params = {"fiscal_year": body.fiscal_year} if body.fiscal_year else {}
    run_id = await rr.queue(
        conn, template_code=template_code, record_id=body.record_id, params=params, fmt=body.format
    )
    job = rr.Job(
        run_id,
        auth.user_id,
        body.format,
        str(tpl["name_en"]),
        "letter",
        template_code=template_code,
        record_id=body.record_id,
        fiscal_year=body.fiscal_year,
    )
    background.add_task(reports_runner(request).submit, job)
    return JSONResponse({"run_id": str(run_id), "status": "queued"}, status_code=202)


async def _own_pdf(
    conn: Any, template_code: str, record_id: Any, fiscal_year: int | None, name: str
) -> Response:
    """A letter for the user's own record, at once: logged as a run (for the stamp), not stored."""
    tpl = await fetch_one(
        conn, "SELECT * FROM hr.letter_templates WHERE template_code = %s", (template_code,)
    )
    assert tpl is not None  # noqa: S101
    row = await src.record(conn, tpl, record_id, fiscal_year)
    run_id = await rr.queue(
        conn,
        template_code=template_code,
        record_id=record_id,
        params={"fiscal_year": fiscal_year} if fiscal_year else {},
        fmt="pdf",
    )
    data = ReportData(
        str(tpl["name_en"]), await letterhead(conn), await rr.stamp_for(conn, run_id), [], [], {}
    )
    content = await rr.render_letter(template_code, data, row, "pdf")
    await conn.execute("UPDATE hr.report_runs SET status = 'running' WHERE id = %s", (run_id,))
    await conn.execute(
        "UPDATE hr.report_runs SET status = 'done', mime_type = 'application/pdf', size_bytes = %s,"
        " finished_at = clock_timestamp() WHERE id = %s",
        (len(content), run_id),
    )
    return Response(content, media_type="application/pdf", headers=download_headers(name))


@router.get("/me/payslips/{run_id}/pdf", response_model=None)
async def my_payslip_pdf(run_id: str, auth: CurrentUserDep) -> Response:
    conn = auth.conn
    record = await fetch_val(
        conn,
        "SELECT re.id FROM hr.pay_run_employees re JOIN hr.pay_runs r ON r.id = re.run_id"
        " WHERE r.id = %s::uuid AND r.status = 'finalised' AND re.employee_id = hr.current_employee_id()",
        (run_id,),
    )
    if record is None:
        raise AppError(404, "not_found", "No finalised payslip for you in this run.")
    return await _own_pdf(conn, "payslip", record, None, "payslip.pdf")


@router.get("/me/tax/certificate/pdf", response_model=None)
async def my_tax_certificate_pdf(fiscal_year: int, auth: CurrentUserDep) -> Response:
    conn = auth.conn
    me = await fetch_val(conn, "SELECT hr.current_employee_id()")
    if me is None:
        raise AppError(404, "not_found", "Your user is not linked to an employee record.")
    return await _own_pdf(conn, "tax_certificate", me, fiscal_year, f"tax_certificate_{fiscal_year}.pdf")
