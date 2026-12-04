"""Pay cycles, calendars and runs (spec 39 E; resource payroll_runs).

Steps of a run, each with a version check: calculate, reset, recalculate (database
functions) and approve, finalise, cancel (status changes; the creator cannot approve or
finalise). calculate, recalculate and finalise use the 300-second statement timeout.
"""

import uuid
from typing import Any

from fastapi import APIRouter, Body, Request, UploadFile
from psycopg import sql

from app.errors import AppError
from app.listing import run_list
from app.register_routes import Actor, mount
from app.schemas.payroll import RunInputList
from app.security.deps import CurrentUserDep
from app.services import payroll as svc
from app.services import registers as eng

TAG = "pay runs"
router = APIRouter(prefix="/api/v1", tags=[TAG])
MAX_CSV_BYTES = 5 * 1024 * 1024


@router.get("/pay-runs/{run_id}")
async def get_run(run_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    """The run with its summary (hr.v_pay_run_summary), component totals and allowed_actions."""
    return await svc.get_run(auth.conn, run_id)


def _step(name: str) -> Actor:
    async def run(conn: Any, record_id: Any, body: Any) -> dict[str, Any]:
        return await svc.run_step(conn, record_id, name, body)

    return run


@router.get("/pay-runs/{run_id}/inputs")
async def inputs(run_id: uuid.UUID, auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.inputs(auth.conn, run_id)


@router.put("/pay-runs/{run_id}/inputs")
async def save_inputs(run_id: uuid.UUID, body: RunInputList, auth: CurrentUserDep) -> list[dict[str, Any]]:
    """Adds or updates each (employee, component) amount; only while draft or calculated."""
    return await svc.save_inputs(auth.conn, run_id, [i.model_dump() for i in body.items])


@router.post("/pay-runs/{run_id}/inputs/import")
async def import_inputs(
    run_id: uuid.UUID, file: UploadFile, auth: CurrentUserDep, commit: bool = False
) -> dict[str, Any]:
    """CSV employee_no, component_code, amount_taka. ?commit=false (default) is a dry run;
    a commit saves only when no row has an error."""
    raw = await file.read(MAX_CSV_BYTES + 1)
    if len(raw) > MAX_CSV_BYTES:
        raise AppError(413, "too_large", "The CSV is larger than 5 MB.")
    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        raise AppError(422, "invalid_csv", "The CSV must be UTF-8 text.") from None
    return await svc.import_inputs(auth.conn, run_id, text, commit)


@router.get("/pay-runs/{run_id}/employees")
async def run_employees(run_id: uuid.UUID, request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    """List pattern; filters held, office, designation, employee; ?office_tree=<office id>
    keeps the employees of that office and every office under it."""
    await eng.require(auth.conn, svc.PAYROLL, "view")
    cond = sql.SQL("run_id = %s")
    params: list[Any] = [run_id]
    tree = request.query_params.get("office_tree")
    if tree:
        try:
            tree_id = uuid.UUID(tree)
        except ValueError:
            raise AppError(422, "invalid_filter", "office_tree must be an office id.") from None
        cond = sql.SQL("run_id = %s AND (office_id = %s OR office_id IN (SELECT hr.office_descendants(%s)))")
        params += [tree_id, tree_id]
    return await run_list(auth.conn, eng.spec_of(svc.RUN_EMPLOYEE_REG), request.query_params, (cond, params))


@router.get("/pay-runs/{run_id}/employees/{employee_id}")
async def run_employee(run_id: uuid.UUID, employee_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    """Every line of the employee in this run, with calc notes."""
    return await svc.run_employee_detail(auth.conn, run_id, employee_id)


@router.get("/pay-runs/{run_id}/exceptions")
async def run_exceptions(run_id: uuid.UUID, auth: CurrentUserDep) -> list[dict[str, Any]]:
    """hr.v_pay_run_exceptions: held, new joiner, leaver, pay change."""
    return await svc.exceptions(auth.conn, run_id)


@router.get("/pay-runs/{run_id}/component-totals")
async def run_component_totals(run_id: uuid.UUID, auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await svc.component_totals(auth.conn, run_id)


@router.get("/pay-runs/{run_id}/payslips/{employee_id}")
async def payslip(run_id: uuid.UUID, employee_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    """hr.v_payslip: header, lines in payslip order and totals."""
    return await svc.payslip(auth.conn, run_id, employee_id)


@router.post("/pay-runs/{run_id}/recalculate")
async def recalculate(
    run_id: uuid.UUID,
    auth: CurrentUserDep,
    body: dict[str, Any] = Body(...),  # noqa: B008
) -> dict[str, Any]:
    """{component_codes, version}: hr.recalculate_components (other lines unchanged)."""
    return await svc.run_step(auth.conn, run_id, "recalculate", body)


mount(router, "/pay-cycles", svc.CYCLES, TAG)
mount(router, "/pay-calendars", svc.CALENDARS, TAG)
mount(
    router,
    "/pay-runs",
    svc.RUNS,
    TAG,
    special_actions={name: _step(name) for name in ("calculate", "reset", "approve", "finalise", "cancel")},
)
