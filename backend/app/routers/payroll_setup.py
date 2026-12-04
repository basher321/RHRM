"""Payroll setup (spec 39 B, C, D; resource payroll_runs): payrolls, pay entities, bank
accounts, components and their versions, formula help, pay groups and assignments."""

import uuid
from datetime import date
from typing import Annotated, Any

from fastapi import APIRouter, Body, Depends, Query

from app.register_routes import mount
from app.routers.employees import EncKeyDep
from app.schemas.payroll import BankAccountIn, FormulaCheck, FormulaTry, GroupComponentList
from app.security.deps import AuthContext, CurrentUserDep, require
from app.services import payroll as svc

TAG = "payroll setup"
router = APIRouter(prefix="/api/v1", tags=[TAG])
OnDate = Annotated[date | None, Query(alias="date")]
PayEdit = Annotated[AuthContext, Depends(require("payroll_runs", "edit"))]


def _on(d: date | None) -> date:
    return d or date.today()


# B. Payroll of an employee, bank accounts ---------------------------------------------------


@router.get("/employees/{employee_id}/payroll")
async def employee_payroll(employee_id: uuid.UUID, auth: CurrentUserDep, on: OnDate = None) -> dict[str, Any]:
    """hr.payroll_for; 422 'payroll_not_unique' when the employee matches 0 or 2+ payrolls."""
    return await svc.payroll_for(auth.conn, employee_id, _on(on))


@router.get("/employees/{employee_id}/bank-accounts")
async def bank_accounts(employee_id: uuid.UUID, auth: CurrentUserDep) -> list[dict[str, Any]]:
    """Bank, branch, last 4 digits, routing and dates; never the full number."""
    return await svc.bank_accounts(auth.conn, employee_id)


@router.post("/employees/{employee_id}/bank-accounts", status_code=201)
async def add_bank_account(employee_id: uuid.UUID, body: BankAccountIn, auth: EncKeyDep) -> dict[str, Any]:
    """Encrypted by hr.set_bank_account with the server key; the response shows the last 4
    only. The previous account ends on the new start date."""
    return await svc.set_bank_account(
        auth.conn,
        employee_id,
        body.bank_name,
        body.branch_name,
        body.account_no,
        body.routing_no,
        body.effective_from,
    )


# C. Components, versions, formulas ------------------------------------------------------------


@router.get("/pay-components/{component_id}")
async def component(component_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    """The component with every version, what it depends on and what uses it."""
    return await svc.component_detail(auth.conn, component_id)


@router.post("/pay-components/{component_id}/versions", status_code=201)
async def add_version(
    component_id: uuid.UUID,
    auth: CurrentUserDep,
    body: dict[str, Any] = Body(...),  # noqa: B008
) -> dict[str, Any]:
    """A new version from effective_from; the open version ends the day before."""
    return await svc.add_version(auth.conn, component_id, body)


@router.patch("/pay-component-versions/{version_id}")
async def update_version(
    version_id: uuid.UUID,
    auth: CurrentUserDep,
    body: dict[str, Any] = Body(...),  # noqa: B008
) -> dict[str, Any]:
    """Only a version not yet used by any pay run (409 'version_in_use')."""
    return await svc.update_version(auth.conn, version_id, body)


@router.get("/pay-formulas/variables")
async def formula_variables(auth: CurrentUserDep) -> list[dict[str, Any]]:
    """Names a formula may use: formula variables and component codes."""
    return await svc.formula_variables(auth.conn)


@router.post("/pay-formulas/check")
async def check_formula(body: FormulaCheck, auth: CurrentUserDep) -> dict[str, Any]:
    """{valid, names} or {valid: false, message} (hr.validate_formula)."""
    return await svc.check_formula(auth.conn, body.formula)


@router.post("/pay-formulas/try")
async def try_formula(body: FormulaTry, auth: CurrentUserDep) -> dict[str, Any]:
    """hr.eval_formula with sample values, e.g. {"BASIC": 5441000}."""
    return await svc.try_formula(auth.conn, body.formula, body.values)


# D. Groups and assignments ---------------------------------------------------------------------


@router.get("/pay-groups/{group_id}/components")
async def group_components(group_id: uuid.UUID, auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.group_components(auth.conn, group_id)


@router.put("/pay-groups/{group_id}/components")
async def set_group_components(
    group_id: uuid.UUID, body: GroupComponentList, auth: PayEdit
) -> list[dict[str, Any]]:
    """Adds or updates the components sent (overrides only where the version's
    override_level allows); components not sent are kept."""
    return await svc.set_group_components(auth.conn, group_id, [i.model_dump() for i in body.items])


@router.get("/pay-groups/{group_id}/rules")
async def group_rules(group_id: uuid.UUID, auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.employee_rows_by(auth.conn, svc.GROUP_RULES, "group_id", group_id)


@router.post("/pay-groups/{group_id}/rules", status_code=201)
async def add_group_rule(
    group_id: uuid.UUID,
    auth: CurrentUserDep,
    body: dict[str, Any] = Body(...),  # noqa: B008
) -> dict[str, Any]:
    return await svc.eng.create_row(auth.conn, svc.GROUP_RULES, {**body, "group_id": str(group_id)})


@router.patch("/pay-groups/{group_id}/rules/{rule_id}")
async def update_group_rule(
    group_id: uuid.UUID,
    rule_id: uuid.UUID,
    auth: CurrentUserDep,
    body: dict[str, Any] = Body(...),  # noqa: B008
) -> dict[str, Any]:
    return await svc.eng.update_row(auth.conn, svc.GROUP_RULES, rule_id, body)


@router.get("/employees/{employee_id}/pay-components")
async def employee_components(
    employee_id: uuid.UUID, auth: CurrentUserDep, on: OnDate = None
) -> dict[str, Any]:
    """hr.employee_components_on (component and source: group / employee) plus the
    employee's own assignment rows."""
    return await svc.employee_components_on(auth.conn, employee_id, _on(on))


@router.post("/employees/{employee_id}/pay-components", status_code=201)
async def add_employee_component(
    employee_id: uuid.UUID,
    auth: CurrentUserDep,
    body: dict[str, Any] = Body(...),  # noqa: B008
) -> dict[str, Any]:
    return await svc.eng.create_row(
        auth.conn, svc.EMPLOYEE_COMPONENTS, {**body, "employee_id": str(employee_id)}
    )


@router.patch("/employees/{employee_id}/pay-components/{row_id}")
async def close_employee_component(
    employee_id: uuid.UUID,
    row_id: uuid.UUID,
    auth: CurrentUserDep,
    body: dict[str, Any] = Body(...),  # noqa: B008
) -> dict[str, Any]:
    """Close an individual assignment with effective_to."""
    return await svc.eng.update_row(auth.conn, svc.EMPLOYEE_COMPONENTS, row_id, body)


mount(router, "/payrolls", svc.PAYROLLS, TAG)
mount(router, "/pay-entities", svc.PAY_ENTITIES, TAG)
mount(router, "/employee-pay-entities", svc.EMPLOYEE_PAY_ENTITIES, TAG)
mount(router, "/pay-components", svc.COMPONENTS, TAG)
mount(router, "/pay-groups", svc.PAY_GROUPS, TAG)
