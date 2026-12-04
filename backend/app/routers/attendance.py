"""Attendance processing, views, exemptions and corrections (spec 36 E).
Resource 'attendance'. Row-level security limits every view to the user's scope."""

import uuid
from datetime import date
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request
from psycopg import sql
from starlette.datastructures import QueryParams

from app.listing import run_list
from app.schemas.attendance import (
    DecisionIn,
    ExemptionIn,
    HrCorrectionIn,
    ProcessIn,
    ProcessRangeIn,
    RevokeIn,
    VersionOnly,
)
from app.security.deps import AuthContext, require
from app.services import attendance as svc

router = APIRouter(prefix="/api/v1", tags=["attendance"])

View = Annotated[AuthContext, Depends(require("attendance", "view"))]
Create = Annotated[AuthContext, Depends(require("attendance", "create"))]
Edit = Annotated[AuthContext, Depends(require("attendance", "edit"))]
Approve = Annotated[AuthContext, Depends(require("attendance", "approve"))]


def _with(params: QueryParams, **extra: Any) -> QueryParams:
    """The request's list parameters plus fixed filters from path or plain query values."""
    items = [(k, v) for k, v in params.multi_items() if k not in extra]
    items += [(k, str(v)) for k, v in extra.items() if v is not None]
    return QueryParams(items)


@router.post("/attendance/process")
async def process(body: ProcessIn, auth: Edit) -> dict[str, Any]:
    return {"date": body.date, "processed": await svc.process(auth.conn, body.date, body.office_id)}


@router.post("/attendance/process-range")
async def process_range(body: ProcessRangeIn, auth: Edit) -> dict[str, Any]:
    return await svc.process_range(auth.conn, body.from_, body.to, body.office_id)


@router.get("/attendance/daily")
async def daily(
    request: Request, auth: View, date: date | None = None, office_tree: uuid.UUID | None = None
) -> dict:
    """List pattern over hr.v_daily_attendance; ?date= and ?office_tree= (that office and
    the offices under it) are shortcuts for the filters."""
    base = None
    if office_tree:
        base = (sql.SQL("office_id IN (SELECT d FROM hr.office_descendants(%s) AS d)"), [office_tree])
    params = _with(request.query_params, **({"f.date.eq": date} if date else {}))
    return await run_list(auth.conn, svc.DAILY, params, base)


@router.get("/attendance/late-absent")
async def late_absent(request: Request, auth: View, date: date | None = None) -> dict[str, Any]:
    """?date= or ?from=&to= (late and absent days)."""
    q = request.query_params
    extra: dict[str, Any] = {"f.status.in": "late,absent"}
    if date:
        extra["f.date.eq"] = date
    elif q.get("from") and q.get("to"):
        extra["f.date.between"] = f"{q['from']},{q['to']}"
    return await run_list(auth.conn, svc.DAILY, _with(q, **extra))


@router.get("/attendance/early-exit")
async def early_exit(request: Request, auth: View) -> dict[str, Any]:
    """?from=&to=&employee_id= (days with an early exit)."""
    q = request.query_params
    extra: dict[str, Any] = {"f.early_exit_minutes.gt": 0}
    if q.get("from") and q.get("to"):
        extra["f.date.between"] = f"{q['from']},{q['to']}"
    if q.get("employee_id"):
        extra["f.employee.eq"] = q["employee_id"]
    return await run_list(auth.conn, svc.DAILY, _with(q, **extra))


@router.get("/attendance/monthly")
async def monthly(request: Request, auth: View, year: int | None = None, month: int | None = None) -> dict:
    extra: dict[str, Any] = {}
    if year:
        extra["f.year.eq"] = year
    if month:
        extra["f.month.eq"] = month
    return await run_list(auth.conn, svc.MONTHLY, _with(request.query_params, **extra))


@router.get("/attendance/date-range-summary")
async def summary(request: Request, auth: View) -> dict[str, Any]:
    """?from=&to=&office_id= -> hr.attendance_summary (one row per employee)."""
    q = request.query_params
    start = date.fromisoformat(q["from"])
    end = date.fromisoformat(q["to"])
    office = uuid.UUID(q["office_id"]) if q.get("office_id") else None
    return {"items": await svc.summary(auth.conn, start, end, office)}


@router.get("/employees/{employee_id}/attendance")
async def employee_attendance(employee_id: uuid.UUID, request: Request, auth: View) -> dict[str, Any]:
    q = request.query_params
    extra: dict[str, Any] = {
        "f.employee.eq": employee_id,
        "page_size": q.get("page_size") or 200,
        "sort": "date",
    }
    if q.get("from") and q.get("to"):
        extra["f.date.between"] = f"{q['from']},{q['to']}"
    return await run_list(auth.conn, svc.DAILY, _with(q, **extra))


@router.get("/employees/{employee_id}/punches")
async def employee_punches(employee_id: uuid.UUID, request: Request, auth: View) -> dict[str, Any]:
    q = request.query_params
    extra: dict[str, Any] = {"f.employee.eq": employee_id, "page_size": q.get("page_size") or 200}
    if q.get("from") and q.get("to"):
        extra["f.date.between"] = f"{q['from']},{q['to']}"
    return await run_list(auth.conn, svc.PUNCHES, _with(q, **extra))


# Exemptions ----------------------------------------------------------------------------


@router.get("/attendance/exemptions")
async def list_exemptions(request: Request, auth: View) -> dict[str, Any]:
    return await run_list(auth.conn, svc.EXEMPTIONS, request.query_params)


@router.post("/attendance/exemptions", status_code=201)
async def create_exemption(body: ExemptionIn, auth: Create) -> dict[str, Any]:
    row = await svc.create(auth.conn, "attendance_exemptions", body.model_dump(), svc.EXEMPTION_FIELDS)
    return await svc.exemption(auth.conn, row["id"])


@router.post("/attendance/exemptions/{exemption_id}/approve")
async def approve_exemption(exemption_id: uuid.UUID, body: VersionOnly, auth: Approve) -> dict[str, Any]:
    return await svc.approve_exemption(auth.conn, exemption_id, body.version)


@router.post("/attendance/exemptions/{exemption_id}/revoke")
async def revoke_exemption(exemption_id: uuid.UUID, body: RevokeIn, auth: Edit) -> dict[str, Any]:
    """Ends the exemption on ends_on (the days after it are processed normally)."""
    return await svc.revoke_exemption(auth.conn, exemption_id, body.version, body.ends_on)


# Corrections (HR) ------------------------------------------------------------------------


@router.get("/attendance/corrections")
async def list_corrections(request: Request, auth: View) -> dict[str, Any]:
    return await run_list(auth.conn, svc.CORRECTIONS, request.query_params)


@router.post("/attendance/corrections", status_code=201)
async def create_correction(body: HrCorrectionIn, auth: Edit) -> dict[str, Any]:
    return await svc.create_correction(auth.conn, body.model_dump())


@router.post("/attendance/corrections/{correction_id}/approve")
async def approve_correction(correction_id: uuid.UUID, body: DecisionIn, auth: Approve) -> dict[str, Any]:
    return await svc.decide_correction(auth.conn, correction_id, body.version, "approved", body.decision_note)


@router.post("/attendance/corrections/{correction_id}/reject")
async def reject_correction(correction_id: uuid.UUID, body: DecisionIn, auth: Approve) -> dict[str, Any]:
    return await svc.decide_correction(auth.conn, correction_id, body.version, "rejected", body.decision_note)
