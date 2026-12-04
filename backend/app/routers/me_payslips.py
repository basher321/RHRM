"""Self-service pay (spec 39 G): the signed-in employee's own payslips (finalised runs
only), pay history (issued fixations), receivables and payables."""

import uuid
from typing import Any

from fastapi import APIRouter

from app.security.deps import CurrentUserDep
from app.services import payroll as svc

router = APIRouter(prefix="/api/v1/me", tags=["self-service: pay"])


@router.get("/payslips")
async def my_payslips(auth: CurrentUserDep) -> list[dict[str, Any]]:
    """Newest first."""
    return await svc.my_payslips(auth.conn)


@router.get("/payslips/{run_id}")
async def my_payslip(run_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.my_payslip(auth.conn, run_id)


@router.get("/pay-history")
async def my_pay_history(auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.my_pay_history(auth.conn)


@router.get("/receivables")
async def my_receivables(auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.my_rows(auth.conn, "receivables")


@router.get("/payables")
async def my_payables(auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.my_rows(auth.conn, "payables")
