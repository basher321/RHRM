"""Income tax (spec 40 D; resource income_tax): tax years, slabs, rules, calculator,
employee profiles, preview, reports and year closing. Slabs and rules change only in an
open year and need approve (database rule)."""

import uuid
from datetime import date
from typing import Annotated, Any

from fastapi import APIRouter, Body, Request
from pydantic import BaseModel, ConfigDict, Field

from app.register_routes import mount
from app.security.deps import CurrentUserDep
from app.services import salary_tax as svc

TAG = "income tax"
JsonBody = Annotated[dict[str, Any], Body()]
router = APIRouter(prefix="/api/v1", tags=[TAG])


class SlabIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    slab_width_poisha: int | None = Field(default=None, gt=0)
    rate_bps: int = Field(ge=0, le=10000)


class SlabList(BaseModel):
    model_config = ConfigDict(extra="forbid")

    items: list[SlabIn] = Field(min_length=1, max_length=20)


class CalculatorIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    fiscal_year: int = Field(ge=2000, le=2200)
    category: str = "general"
    income_poisha: int = Field(ge=0)


@router.get("/tax/years/{fiscal_year}/slabs")
async def slabs(fiscal_year: int, auth: CurrentUserDep, category: str | None = None) -> list[dict[str, Any]]:
    return await svc.slabs(auth.conn, fiscal_year, category)


@router.put("/tax/years/{fiscal_year}/slabs/{category}")
async def replace_slabs(
    fiscal_year: int, category: str, body: SlabList, auth: CurrentUserDep
) -> list[dict[str, Any]]:
    """The slabs of one category in order; the last one may have no width (the rest)."""
    return await svc.replace_slabs(auth.conn, fiscal_year, category, [i.model_dump() for i in body.items])


@router.get("/tax/years/{fiscal_year}/rules")
async def rules(fiscal_year: int, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.rules(auth.conn, fiscal_year)


@router.put("/tax/years/{fiscal_year}/rules")
async def save_rules(
    fiscal_year: int,
    auth: CurrentUserDep,
    body: JsonBody,
) -> dict[str, Any]:
    return await svc.save_rules(auth.conn, fiscal_year, body)


@router.post("/tax/years/{fiscal_year}/close")
async def close_year(fiscal_year: int, auth: CurrentUserDep) -> dict[str, Any]:
    """hr.close_tax_year: per-employee differences and the payables / receivables created."""
    return await svc.close_year(auth.conn, fiscal_year)


@router.post("/tax/calculator")
async def calculator(body: CalculatorIn, auth: CurrentUserDep) -> dict[str, Any]:
    """hr.tax_on_income for checking the slabs."""
    return await svc.calculator(auth.conn, body.fiscal_year, body.category, body.income_poisha)


@router.get("/tax/profiles")
async def profiles(request: Request, auth: CurrentUserDep, fiscal_year: int | None = None) -> dict[str, Any]:
    return await svc.profiles(auth.conn, request.query_params, fiscal_year)


@router.get("/employees/{employee_id}/tax-profile")
async def employee_profile(employee_id: uuid.UUID, fiscal_year: int, auth: CurrentUserDep) -> dict[str, Any]:
    return await svc.profile(auth.conn, employee_id, fiscal_year)


@router.put("/employees/{employee_id}/tax-profile")
async def save_employee_profile(
    employee_id: uuid.UUID,
    auth: CurrentUserDep,
    body: JsonBody,
) -> dict[str, Any]:
    """{fiscal_year, taxpayer_category, area, declared_investment_poisha, other_income_poisha}."""
    return await svc.save_profile(auth.conn, employee_id, body)


@router.get("/employees/{employee_id}/tax-preview")
async def tax_preview(
    employee_id: uuid.UUID, fiscal_year: int, period_end: date, auth: CurrentUserDep
) -> dict[str, Any]:
    """hr.compute_annual_tax for the period; nothing is saved."""
    return await svc.preview(auth.conn, employee_id, fiscal_year, period_end)


def _report(name: str) -> Any:
    async def endpoint(
        request: Request,
        auth: CurrentUserDep,
        fiscal_year: int | None = None,
        employee_id: uuid.UUID | None = None,
    ) -> dict[str, Any]:
        return await svc.tax_report(auth.conn, name, request.query_params, fiscal_year, employee_id)

    return endpoint


for _name in svc.REPORTS:
    router.add_api_route(f"/tax/{_name}", _report(_name), methods=["GET"], name=f"tax_{_name}", tags=[TAG])

mount(router, "/tax/years", svc.TAX_YEARS, TAG)
