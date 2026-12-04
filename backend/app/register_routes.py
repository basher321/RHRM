"""Mounts the standard register routes for one Register definition on a router (spec 39):

  GET    {path}                    list pattern (filters, keyword, sort, paging)
  GET    {path}/{id}               one record
  POST   {path}                    create
  PATCH  {path}/{id}               edit (with version)
  POST   {path}/{id}/{action}      status action (with version)

The register engine checks the permission of each call; the database enforces every rule.
The frontend's generic Register screen uses exactly this contract.
"""

from collections.abc import Awaitable, Callable, Mapping
from typing import Any

from fastapi import APIRouter, Body, Request
from psycopg import AsyncConnection

from app.security.deps import CurrentUserDep
from app.services import registers as eng

Creator = Callable[[AsyncConnection[Any], Mapping[str, Any]], Awaitable[dict[str, Any]]]
Updater = Callable[[AsyncConnection[Any], Any, Mapping[str, Any]], Awaitable[dict[str, Any]]]
Actor = Callable[[AsyncConnection[Any], Any, Mapping[str, Any]], Awaitable[dict[str, Any]]]


def mount(
    router: APIRouter,
    path: str,
    reg: eng.Register,
    tag: str,
    *,
    create: Creator | None = None,
    update: Updater | None = None,
    special_actions: Mapping[str, Actor] | None = None,
) -> None:
    name = path.strip("/").replace("/", "_").replace("-", "_")

    async def list_rows(request: Request, auth: CurrentUserDep) -> dict[str, Any]:
        return await eng.list_rows(auth.conn, reg, request.query_params)

    async def get_one(record_id: str, auth: CurrentUserDep) -> dict[str, Any]:
        await eng.require(auth.conn, reg.resource, "view")
        return await eng.get_row(auth.conn, reg, record_id)

    router.add_api_route(path, list_rows, methods=["GET"], name=f"list_{name}", tags=[tag])
    router.add_api_route(path + "/{record_id}", get_one, methods=["GET"], name=f"get_{name}", tags=[tag])

    if reg.create:

        async def create_row(auth: CurrentUserDep, body: dict[str, Any] = Body(...)) -> dict[str, Any]:  # noqa: B008
            if create is not None:
                return await create(auth.conn, body)
            return await eng.create_row(auth.conn, reg, body)

        router.add_api_route(
            path, create_row, methods=["POST"], status_code=201, name=f"create_{name}", tags=[tag]
        )

    if reg.edit:

        async def update_row(
            record_id: str,
            auth: CurrentUserDep,
            body: dict[str, Any] = Body(...),  # noqa: B008
        ) -> dict[str, Any]:
            if update is not None:
                return await update(auth.conn, record_id, body)
            return await eng.update_row(auth.conn, reg, record_id, body)

        router.add_api_route(
            path + "/{record_id}", update_row, methods=["PATCH"], name=f"update_{name}", tags=[tag]
        )

    if reg.actions:
        specials = dict(special_actions or {})

        async def run_action(
            record_id: str,
            action: str,
            auth: CurrentUserDep,
            body: dict[str, Any] = Body(default={}),  # noqa: B008
        ) -> dict[str, Any]:
            if action in specials:
                return await specials[action](auth.conn, record_id, body)
            return await eng.run_action(auth.conn, reg, record_id, action, body)

        router.add_api_route(
            path + "/{record_id}/{action}", run_action, methods=["POST"], name=f"action_{name}", tags=[tag]
        )
