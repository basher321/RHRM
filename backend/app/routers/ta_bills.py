"""T.A. bills and DA rates (spec 40 B; resource salary_allowances). A bill is submitted,
checked and approved by three different users; approval recovers an open T.A. advance and
creates a payable for the rest (database triggers)."""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Body, Request

from app.listing import run_list
from app.register_routes import mount
from app.security.deps import CurrentUserDep
from app.services import registers as eng
from app.services import salary_tax as svc

TAG = "T.A. bills"
JsonBody = Annotated[dict[str, Any], Body()]
router = APIRouter(prefix="/api/v1", tags=[TAG])


@router.get("/ta/travelling-bill-report")
async def travelling_bill_report(request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    """Filters status, office, employee, first_journey / last_journey ranges; ?office_tree=."""
    await eng.require(auth.conn, svc.SAL, "view")
    base = None
    tree = request.query_params.get("office_tree")
    if tree:
        from psycopg import sql  # noqa: PLC0415

        from app.errors import AppError  # noqa: PLC0415

        try:
            tree_id = uuid.UUID(tree)
        except ValueError:
            raise AppError(422, "invalid_filter", "office_tree must be an office id.") from None
        base = (
            sql.SQL("(office_id = %s OR office_id IN (SELECT hr.office_descendants(%s)))"),
            [tree_id, tree_id],
        )
    return await run_list(auth.conn, svc.TRAVELLING_BILLS, request.query_params, base)


@router.get("/ta/bills/{bill_id}")
async def bill(bill_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    """The bill with its lines and allowed_actions."""
    await eng.require(auth.conn, svc.SAL, "view")
    return await svc.bill_detail(auth.conn, bill_id)


@router.post("/ta/bills/{bill_id}/lines", status_code=201)
async def add_line(
    bill_id: uuid.UUID,
    auth: CurrentUserDep,
    body: JsonBody,
) -> dict[str, Any]:
    """Only while the bill is a draft; DA rate and line total come from the database."""
    return await svc.add_line(auth.conn, bill_id, body)


@router.patch("/ta-bill-lines/{line_id}")
async def update_line(
    line_id: uuid.UUID,
    auth: CurrentUserDep,
    body: JsonBody,
) -> dict[str, Any]:
    return await svc.update_line(auth.conn, line_id, body)


def _bill_action(name: str) -> Any:
    async def run(conn: Any, record_id: Any, body: Any) -> dict[str, Any]:
        return await svc.bill_action(conn, record_id, name, body)

    return run


mount(router, "/ta/da-rates", svc.DA_RATES, TAG)
mount(
    router,
    "/ta/bills",
    svc.TA_BILLS,
    TAG,
    create=svc.create_bill,
    special_actions={n: _bill_action(n) for n in svc.TA_BILLS.actions},
)
