"""Employee self-service leave (spec 36 G): own account, own applications (apply,
withdraw) and the applications the user may recommend or approve."""

import uuid
from datetime import date
from typing import Any

from fastapi import APIRouter

from app.crud import rows
from app.db import fetch_val
from app.errors import AppError
from app.schemas.attendance import ApplicationIn, VersionOnly
from app.security.deps import CurrentUserDep
from app.services import leave as svc

router = APIRouter(prefix="/api/v1/me/leave", tags=["self service: leave"])

_MINE = (
    "SELECT v.*, a.id, a.leave_type_id, a.reason, a.decision_note, a.updated_at,"
    " (a.days_x100 / 100)::text || '.' || lpad(mod(a.days_x100, 100)::text, 2, '0') AS days_text"
    " FROM hr.v_leave_applications v JOIN hr.leave_applications a ON a.id = v.application_id"
    " WHERE a.employee_id = %s ORDER BY a.from_date DESC"
)
_TO_DECIDE = (
    "SELECT v.*, a.id, a.leave_type_id, a.reason, a.updated_at,"
    " (a.days_x100 / 100)::text || '.' || lpad(mod(a.days_x100, 100)::text, 2, '0') AS days_text"
    " FROM hr.v_leave_applications v JOIN hr.leave_applications a ON a.id = v.application_id"
    " WHERE a.status IN ('submitted', 'recommended') AND a.submitted_by <> hr.current_user_id()"
    "   AND a.employee_id IS DISTINCT FROM hr.current_employee_id()"
    "   AND (hr.has_permission('leave', 'approve') OR hr.has_permission('leave', 'edit'))"
    " ORDER BY a.from_date"
)


async def _me(auth: Any) -> uuid.UUID:
    employee = await fetch_val(auth.conn, "SELECT hr.current_employee_id()")
    if employee is None:
        raise AppError(403, "no_employee", "Your user is not linked to an employee record.")
    return employee


@router.get("/account")
async def my_account(auth: CurrentUserDep, as_of: date | None = None) -> list[dict[str, Any]]:
    return await svc.account(auth.conn, await _me(auth), as_of or date.today())


@router.get("/applications")
async def my_applications(auth: CurrentUserDep) -> dict[str, Any]:
    return {"items": await rows(auth.conn, _MINE, (await _me(auth),))}


@router.post("/applications", status_code=201)
async def apply(body: ApplicationIn, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.apply(auth.conn, {**body.model_dump(), "employee_id": await _me(auth)})


@router.post("/applications/{application_id}/withdraw")
async def withdraw(application_id: uuid.UUID, body: VersionOnly, auth: CurrentUserDep) -> dict[str, Any]:
    await _me(auth)
    return await svc.move(auth.conn, application_id, body.version, "withdrawn", {})


@router.get("/approvals")
async def to_decide(auth: CurrentUserDep) -> dict[str, Any]:
    """Applications the user can recommend (leave edit) or decide (leave approve); the
    actions are POST /api/v1/leave/applications/{id}/recommend | approve | reject."""
    return {"items": await rows(auth.conn, _TO_DECIDE)}
