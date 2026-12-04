"""Leave (spec 36 F, G): types, accounts, ledger entries, applications and their actions,
day count, runs, encashment and reports. Resource 'leave'. The database decides who may
recommend, approve, reject, cancel, curtail or withdraw."""

import re
import uuid
from datetime import date
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request
from starlette.datastructures import QueryParams

from app.crud import insert, rows
from app.db import fetch_val
from app.listing import run_list
from app.schemas.attendance import (
    AccrualIn,
    CasualYearIn,
    CurtailIn,
    DayCountIn,
    DecisionIn,
    EncashIn,
    HrApplicationIn,
    LeaveTypeIn,
    LeaveTypePatch,
    LedgerEntryIn,
    VersionOnly,
)
from app.schemas.common import changes_of
from app.security.deps import AuthContext, CurrentUserDep, require
from app.services import leave as svc
from app.updating import apply_update

router = APIRouter(prefix="/api/v1", tags=["leave"])

View = Annotated[AuthContext, Depends(require("leave", "view"))]
Create = Annotated[AuthContext, Depends(require("leave", "create"))]
Edit = Annotated[AuthContext, Depends(require("leave", "edit"))]
Approve = Annotated[AuthContext, Depends(require("leave", "approve"))]


def _with(params: QueryParams, **extra: Any) -> QueryParams:
    items = [(k, v) for k, v in params.multi_items() if k not in extra]
    items += [(k, str(v)) for k, v in extra.items() if v is not None]
    return QueryParams(items)


# Types ---------------------------------------------------------------------------------


@router.get("/leave/types")
async def list_types(request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    """Every signed-in user can read the leave types (needed to apply)."""
    return await run_list(auth.conn, svc.TYPES, request.query_params)


@router.post("/leave/types", status_code=201)
async def create_type(body: LeaveTypeIn, auth: Edit) -> dict[str, Any]:
    values = body.model_dump()
    if values["leave_code"] is None:
        values["leave_code"] = (
            re.sub(r"[^a-z0-9]+", "_", values["name_en"].lower()).strip("_")[:40] or "leave"
        )
    return await insert(auth.conn, ("hr", "leave_types"), values, svc.TYPE_FIELDS)


@router.patch("/leave/types/{type_id}")
async def update_type(type_id: uuid.UUID, body: LeaveTypePatch, auth: Edit) -> dict[str, Any]:
    return await apply_update(
        auth.conn, ("hr", "leave_types"), type_id, body.version, changes_of(body), svc.TYPE_EDIT
    )


# Account and ledger ----------------------------------------------------------------------


@router.get("/employees/{employee_id}/leave-account")
async def leave_account(
    employee_id: uuid.UUID, auth: View, as_of: date | None = None
) -> list[dict[str, Any]]:
    return await svc.account(auth.conn, employee_id, as_of or date.today())


@router.get("/employees/{employee_id}/leave-ledger")
async def leave_ledger(employee_id: uuid.UUID, auth: View, type: str | None = None) -> list[dict[str, Any]]:  # noqa: A002
    return await svc.ledger(auth.conn, employee_id, type)


@router.post("/employees/{employee_id}/leave-ledger/opening", status_code=201)
async def opening(employee_id: uuid.UUID, body: LedgerEntryIn, auth: Approve) -> dict[str, Any]:
    return await svc.ledger_entry(auth.conn, employee_id, "opening", body.model_dump())


@router.post("/employees/{employee_id}/leave-ledger/adjustment", status_code=201)
async def adjustment(employee_id: uuid.UUID, body: LedgerEntryIn, auth: Approve) -> dict[str, Any]:
    return await svc.ledger_entry(auth.conn, employee_id, "adjustment", body.model_dump())


# Applications --------------------------------------------------------------------------


@router.get("/leave/applications")
async def list_applications(request: Request, auth: View) -> dict[str, Any]:
    """Fields employee, type (leave_code), status, office, from_date, to_date, employee_name."""
    return await run_list(auth.conn, svc.APPLICATIONS, request.query_params)


@router.get("/leave/applications/{application_id}")
async def get_application(application_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.application(auth.conn, application_id)


@router.post("/leave/applications", status_code=201)
async def create_application(body: HrApplicationIn, auth: Create) -> dict[str, Any]:
    return await svc.apply(auth.conn, body.model_dump())


# The actions need no API permission of their own: the database checks the actor (own
# record, submitter, recommender with edit, approver with approve) and answers 403 / 422.


@router.post("/leave/applications/{application_id}/recommend")
async def recommend(application_id: uuid.UUID, body: DecisionIn, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.move(
        auth.conn, application_id, body.version, "recommended", {"decision_note": body.decision_note}
    )


@router.post("/leave/applications/{application_id}/approve")
async def approve(application_id: uuid.UUID, body: DecisionIn, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.move(
        auth.conn, application_id, body.version, "approved", {"decision_note": body.decision_note}
    )


@router.post("/leave/applications/{application_id}/reject")
async def reject(application_id: uuid.UUID, body: DecisionIn, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.move(
        auth.conn, application_id, body.version, "rejected", {"decision_note": body.decision_note}
    )


@router.post("/leave/applications/{application_id}/cancel")
async def cancel(application_id: uuid.UUID, body: DecisionIn, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.move(
        auth.conn, application_id, body.version, "cancelled", {"decision_note": body.decision_note}
    )


@router.post("/leave/applications/{application_id}/curtail")
async def curtail(application_id: uuid.UUID, body: CurtailIn, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.move(
        auth.conn,
        application_id,
        body.version,
        "curtailed",
        {"rejoined_on": body.rejoined_on, "decision_note": body.decision_note},
    )


@router.post("/leave/applications/{application_id}/withdraw")
async def withdraw(application_id: uuid.UUID, body: VersionOnly, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.move(auth.conn, application_id, body.version, "withdrawn", {})


@router.post("/leave/day-count")
async def day_count(body: DayCountIn, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.day_count(auth.conn, body.employee_id, body.leave_type_id, body.from_, body.to)


# Runs ----------------------------------------------------------------------------------


@router.post("/leave/accrual")
async def accrual(body: AccrualIn, auth: Approve) -> dict[str, Any]:
    """Credits leave earned in the month (an ended month only; a second run adds nothing)."""
    credited = await rows(auth.conn, "SELECT * FROM hr.run_leave_accrual(%s)", (body.month.replace(day=1),))
    count = sum(1 for r in credited if r["credited_x100"] > 0)
    return {"month": body.month.replace(day=1), "credited": count, "items": credited}


@router.post("/leave/casual-year")
async def casual_year(body: CasualYearIn, auth: Approve) -> dict[str, Any]:
    result = await fetch_val(
        auth.conn, "SELECT count(*) FROM hr.run_casual_leave_year(%s::smallint)", (body.year,)
    )
    return {"year": body.year, "credited": int(result or 0)}


# Encashment ----------------------------------------------------------------------------


@router.post("/employees/{employee_id}/leave-encashments", status_code=201)
async def propose_encashment(employee_id: uuid.UUID, body: EncashIn, auth: Create) -> dict[str, Any]:
    new_id = await fetch_val(
        auth.conn, "SELECT hr.propose_leave_encashment(%s, %s)", (employee_id, body.encash_date)
    )
    return await svc.encashment(auth.conn, new_id)


@router.post("/leave/encashments/{encashment_id}/approve")
async def approve_encashment(encashment_id: uuid.UUID, body: VersionOnly, auth: Approve) -> dict[str, Any]:
    await apply_update(
        auth.conn,
        ("hr", "leave_encashments"),
        encashment_id,
        body.version,
        {"status": "approved"},
        {"status"},
    )
    return await svc.encashment(auth.conn, encashment_id)


@router.get("/leave/encashments")
async def list_encashments(request: Request, auth: View) -> dict[str, Any]:
    return await run_list(auth.conn, svc.ENCASHMENTS, request.query_params)


# Reports -------------------------------------------------------------------------------


@router.get("/leave/balances")
async def balances(request: Request, auth: View) -> dict[str, Any]:
    return await run_list(auth.conn, svc.BALANCES, request.query_params)


@router.get("/leave/history")
async def history(request: Request, auth: View) -> dict[str, Any]:
    """?f.pay_rule.eq=full|half|none for with / half / without pay."""
    return await run_list(auth.conn, svc.HISTORY, request.query_params)


@router.get("/leave/month-wise-privilege")
async def month_wise_privilege(request: Request, auth: View, year: int | None = None) -> dict[str, Any]:
    return await run_list(
        auth.conn, svc.PRIVILEGE, _with(request.query_params, **({"f.year.eq": year} if year else {}))
    )


@router.get("/leave/unpaid")
async def unpaid(request: Request, auth: View, month: str | None = None) -> dict[str, Any]:
    extra: dict[str, Any] = {}
    if month:
        y, m = month.split("-")[:2]
        extra = {"f.year.eq": int(y), "f.month.eq": int(m)}
    return await run_list(auth.conn, svc.UNPAID, _with(request.query_params, **extra))
