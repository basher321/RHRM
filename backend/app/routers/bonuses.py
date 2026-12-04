"""Bonuses (spec 40 C): bonus types (salary_allowances), bonus runs created on the pay run
routes (payroll_runs) and the bonus / LFA lists."""

import uuid
from datetime import date
from typing import Any

from fastapi import APIRouter, Request
from pydantic import BaseModel, ConfigDict, Field

from app.register_routes import mount
from app.security.deps import CurrentUserDep
from app.services import salary_tax as svc

TAG = "bonuses"
router = APIRouter(prefix="/api/v1", tags=[TAG])


class BonusRunIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    payroll_id: uuid.UUID
    bonus_code: str = Field(min_length=1, max_length=60)
    period_key: str = Field(min_length=1, max_length=40)
    pay_date: date
    office_scope_id: uuid.UUID | None = None


@router.post("/bonus-runs", status_code=201)
async def create_bonus_run(body: BonusRunIn, auth: CurrentUserDep) -> dict[str, Any]:
    """hr.create_bonus_run; continue with /pay-runs/{id}/calculate, approve, finalise (and
    /inputs for incentive or ex-gratia amounts)."""
    return await svc.create_bonus_run(
        auth.conn, body.payroll_id, body.bonus_code, body.period_key, body.pay_date, body.office_scope_id
    )


@router.get("/bonus-lists/bonus")
async def bonus_list(
    request: Request, auth: CurrentUserDep, fiscal_year: int | None = None, bonus_code: str | None = None
) -> dict[str, Any]:
    return await svc.bonus_list(auth.conn, request.query_params, fiscal_year, bonus_code)


@router.get("/bonus-lists/lfa")
async def lfa_list(request: Request, auth: CurrentUserDep, fiscal_year: int | None = None) -> dict[str, Any]:
    return await svc.bonus_list(auth.conn, request.query_params, fiscal_year, None, lfa=True)


mount(router, "/bonus-types", svc.BONUS_TYPES, TAG)
