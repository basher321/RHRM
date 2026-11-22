"""The signed-in employee's own record, read-only: /api/v1/me/employee (spec 33 I).

Row-level security lets a linked user see their own record even without
employee_records 'view'; field rules still apply. 404 'no_linked_employee' when the
user has no employee record.
"""

from typing import Any, LiteralString

from fastapi import APIRouter, Request

from app.db import fetch_val
from app.errors import AppError
from app.listing import run_list
from app.security.deps import AuthContext, CurrentUserDep
from app.services import documents, employees
from app.services import employee_background as background

router = APIRouter(prefix="/api/v1/me/employee", tags=["self-service"])

_ME: LiteralString = "SELECT hr.current_employee_id()"


async def _employee_id(auth: AuthContext) -> Any:
    employee_id = await fetch_val(auth.conn, _ME)
    if employee_id is None:
        raise AppError(404, "no_linked_employee", "Your user account is not linked to an employee record.")
    return employee_id


@router.get("")
async def my_record(auth: CurrentUserDep) -> dict[str, Any]:
    return await employees.record(auth.conn, await _employee_id(auth))


@router.get("/documents")
async def my_documents(request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    employee_id = await _employee_id(auth)
    return await run_list(
        auth.conn, documents.DOCUMENTS, request.query_params, documents.employee_filter(employee_id)
    )


@router.get("/service-book")
async def my_service_book(auth: CurrentUserDep) -> list[dict[str, Any]]:
    return await employees.service_book(auth.conn, await _employee_id(auth))


@router.get("/{kind}")
async def my_background(kind: str, auth: CurrentUserDep) -> list[dict[str, Any]]:
    """education, banking-diplomas, professional-degrees, computer-courses,
    prior-experience or siblings."""
    found = background.BY_URL.get(kind)
    if found is None:
        raise AppError(404, "not_found", f"Unknown list '{kind}'.", {"allowed": sorted(background.BY_URL)})
    return await background.list_rows(auth.conn, found, await _employee_id(auth))
