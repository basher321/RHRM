"""Salary statement and lunch subsidy of a pay run (spec 40 A; resource salary_allowances).
Full account numbers: approvers on payroll_runs only, never logged, never cached."""

import uuid
from typing import Any

from fastapi import APIRouter, Request, Response

from app.routers.employees import EncKeyDep
from app.security.deps import CurrentUserDep
from app.services import salary_tax as svc

router = APIRouter(prefix="/api/v1", tags=["salary reports"])


@router.get("/pay-runs/{run_id}/salary-statement")
async def salary_statement(run_id: uuid.UUID, request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    """Sl., name, designation, office, account (bank and last 4 only), net, comments."""
    return await svc.salary_statement(auth.conn, run_id, request.query_params)


@router.post("/pay-runs/{run_id}/salary-statement/full-accounts")
async def full_accounts(run_id: uuid.UUID, response: Response, auth: EncKeyDep) -> dict[str, Any]:
    """The statement with full account numbers (finalised runs; approve on payroll_runs).
    The database records the reveal."""
    response.headers["Cache-Control"] = "no-store"
    return {"items": await svc.full_accounts(auth.conn, run_id)}


@router.get("/pay-runs/{run_id}/lunch-subsidy")
async def lunch_subsidy(run_id: uuid.UUID, request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    """Sl., name, designation, office, working days, attendance days, amount."""
    return await svc.lunch_subsidy(auth.conn, run_id, request.query_params)
