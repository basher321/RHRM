"""Receivables and payables (spec 39 F; resource payroll_runs). A second user approves; an
approved receivable is recovered by finalised pay runs; a payable paid by bank or cash is
marked paid here, one paid by payroll is paid by the pay run."""

import uuid
from typing import Any

from fastapi import APIRouter

from app.register_routes import mount
from app.security.deps import CurrentUserDep
from app.services import payroll as svc

TAG = "receivables and payables"
router = APIRouter(prefix="/api/v1", tags=[TAG])


@router.get("/employees/{employee_id}/receivables")
async def employee_receivables(employee_id: uuid.UUID, auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.employee_rows_by(auth.conn, svc.RECEIVABLES, "employee_id", employee_id)


@router.get("/employees/{employee_id}/payables")
async def employee_payables(employee_id: uuid.UUID, auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.employee_rows_by(auth.conn, svc.PAYABLES, "employee_id", employee_id)


mount(router, "/receivables", svc.RECEIVABLES, TAG)
mount(router, "/payables", svc.PAYABLES, TAG, special_actions={"mark-paid": svc.mark_paid})
