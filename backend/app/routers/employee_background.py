"""Background lists: /api/v1/employees/{id}/<kind> and /api/v1/employee-<kind>/{row_id}
(spec 33 D) for education, banking-diplomas, professional-degrees, computer-courses,
prior-experience and siblings; spouses and children (spec 47, NID stored encrypted).
Resource 'employee_records'.

The routes are added per kind (so each has its own body model in the API docs).
"""

import uuid
from collections.abc import Awaitable, Callable
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request

from app.schemas.common import changes_of
from app.security.deps import AuthContext, require
from app.services import employee_background as background

router = APIRouter(prefix="/api/v1", tags=["employee background"])

View = Annotated[AuthContext, Depends(require("employee_records", "view"))]
Edit = Annotated[AuthContext, Depends(require("employee_records", "edit"))]


def _routes_for(kind: background.Kind) -> None:
    create_model = kind.create_model
    patch_model = kind.patch_model

    async def with_key(request: Request, auth: AuthContext) -> None:
        """Spouses / children: the server key for this transaction, to encrypt an NID."""
        key = request.app.state.settings.enc_key
        if kind.secret and key is not None:
            await auth.conn.execute("SELECT set_config('app.enc_key', %s, true)", (key.get_secret_value(),))

    async def list_rows(employee_id: uuid.UUID, auth: View) -> list[dict[str, Any]]:
        return await background.list_rows(auth.conn, kind, employee_id)

    async def add_row(
        employee_id: uuid.UUID,
        body: create_model,
        request: Request,
        auth: Edit,  # type: ignore[valid-type]
    ) -> dict[str, Any]:
        await with_key(request, auth)
        return await background.add_row(auth.conn, kind, employee_id, body)

    async def update_row(
        row_id: uuid.UUID,
        body: patch_model,
        request: Request,
        auth: Edit,  # type: ignore[valid-type]
    ) -> dict[str, Any]:
        await with_key(request, auth)
        return await background.update_row(
            auth.conn, kind, row_id, body.version, changes_of(body), getattr(body, "nid", None)
        )

    handlers: tuple[tuple[str, str, Callable[..., Awaitable[Any]], int], ...] = (
        ("GET", f"/employees/{{employee_id}}/{kind.url}", list_rows, 200),
        ("POST", f"/employees/{{employee_id}}/{kind.url}", add_row, 201),
        ("PATCH", f"/employee-{kind.url}/{{row_id}}", update_row, 200),
    )
    for method, path, endpoint, status in handlers:
        name = f"{endpoint.__name__}_{kind.url.replace('-', '_')}"
        endpoint.__name__ = name
        router.add_api_route(path, endpoint, methods=[method], status_code=status, name=name)


for _kind in background.KINDS:
    _routes_for(_kind)


@router.get("/employees/{employee_id}/highest-education")
async def highest_education(employee_id: uuid.UUID, auth: View) -> dict[str, Any] | None:
    """The highest qualification (hr.v_employee_highest_education), or null."""
    return await background.highest_education(auth.conn, employee_id)
