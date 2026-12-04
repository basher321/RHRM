"""Employee self-service attendance (spec 36 C): own punch, own days, own summary and
own correction requests. Any signed-in user linked to an employee record."""

import uuid
from datetime import date
from typing import Any

from fastapi import APIRouter

from app.crud import rows
from app.db import fetch_one, fetch_val
from app.errors import AppError
from app.schemas.attendance import CorrectionIn, SelfPunchIn, VersionOnly
from app.security.deps import CurrentUserDep
from app.services import attendance as svc
from app.updating import apply_update

router = APIRouter(prefix="/api/v1/me/attendance", tags=["self service: attendance"])


async def _me(auth: Any) -> uuid.UUID:
    employee = await fetch_val(auth.conn, "SELECT hr.current_employee_id()")
    if employee is None:
        raise AppError(403, "no_employee", "Your user is not linked to an employee record.")
    return employee


def _month(month: str | None) -> tuple[date, date]:
    first = date.fromisoformat((month or date.today().isoformat()[:7]) + "-01")
    nxt = date(first.year + (first.month == 12), first.month % 12 + 1, 1)
    return first, nxt


@router.post("/punch")
async def punch(body: SelfPunchIn, auth: CurrentUserDep) -> dict[str, Any]:
    await _me(auth)
    row = await fetch_one(
        auth.conn,
        "SELECT * FROM hr.self_punch(%s, %s, %s, %s)",
        (body.kind, body.lat_e6, body.lon_e6, body.accuracy_m),
    )
    assert row is not None  # noqa: S101
    return row


@router.get("")
async def my_days(auth: CurrentUserDep, month: str | None = None) -> dict[str, Any]:
    """?month=YYYY-MM: own days with in / out, status, late, early exit, overtime."""
    me = await _me(auth)
    first, nxt = _month(month)
    items = await rows(
        auth.conn,
        "SELECT * FROM hr.v_daily_attendance WHERE employee_id = %s AND att_date >= %s AND att_date < %s"
        " ORDER BY att_date",
        (me, first, nxt),
    )
    return {"items": items}


@router.get("/summary")
async def my_summary(auth: CurrentUserDep, month: str | None = None) -> dict[str, Any]:
    me = await _me(auth)
    first, _ = _month(month)
    row = await fetch_one(
        auth.conn,
        "SELECT * FROM hr.v_monthly_attendance WHERE employee_id = %s AND year = %s AND month = %s",
        (me, first.year, first.month),
    )
    return row or {"year": first.year, "month": first.month, "working_days": 0}


@router.get("/corrections")
async def my_corrections(auth: CurrentUserDep) -> dict[str, Any]:
    me = await _me(auth)
    return {
        "items": await rows(
            auth.conn,
            svc._CORRECTIONS_SQL + " WHERE c.employee_id = %s ORDER BY c.att_date DESC",  # noqa: SLF001
            (me,),
        )
    }


@router.post("/corrections", status_code=201)
async def request_correction(body: CorrectionIn, auth: CurrentUserDep) -> dict[str, Any]:
    me = await _me(auth)
    return await svc.create_correction(auth.conn, {**body.model_dump(), "employee_id": me})


@router.post("/corrections/{correction_id}/withdraw")
async def withdraw(correction_id: uuid.UUID, body: VersionOnly, auth: CurrentUserDep) -> dict[str, Any]:
    await _me(auth)
    await apply_update(
        auth.conn,
        ("hr", "attendance_corrections"),
        correction_id,
        body.version,
        {"status": "withdrawn"},
        {"status"},
    )
    return await svc.correction(auth.conn, correction_id)
