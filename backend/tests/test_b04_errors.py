"""b04: a unique violation -> 409, a check violation -> 422 with the database message, a
forbidden insert -> 403, an unknown route -> 404; every body has the error shape and the
request_id. The test routes run their SQL in one transaction that the error rolls back."""

import uuid

import httpx
from fastapi import FastAPI

from app.context import CtxDep
from app.db import DbDep, execute

_INSERT_PARAM = (
    "INSERT INTO hr.system_parameters"
    " (param_key, category, value_type, param_value, effective_from, description_en)"
    " VALUES (%s, %s, 'text', 'b04', DATE '2000-01-01', 'b04 error test')"
)


def _add_test_routes(app: FastAPI) -> None:
    async def unique_violation(ctx: CtxDep, db: DbDep) -> dict[str, str]:
        key = f"b04_unique_{uuid.uuid4().hex}"
        async with db.transaction(ctx) as conn:
            await execute(conn, _INSERT_PARAM, (key, "system"))
            await execute(conn, _INSERT_PARAM, (key, "system"))
        return {"status": "unexpected"}

    async def check_violation(ctx: CtxDep, db: DbDep) -> dict[str, str]:
        async with db.transaction(ctx) as conn:
            await execute(conn, _INSERT_PARAM, (f"b04_check_{uuid.uuid4().hex}", "not_a_category"))
        return {"status": "unexpected"}

    async def forbidden_insert(ctx: CtxDep, db: DbDep) -> dict[str, str]:
        async with db.transaction(ctx) as conn:
            await execute(
                conn, "INSERT INTO hr.geo_divisions (code, name_en, name_bn) VALUES ('B04', 'B04', 'B04')"
            )
        return {"status": "unexpected"}

    app.add_api_route("/api/v1/_test/unique", unique_violation, methods=["POST"])
    app.add_api_route("/api/v1/_test/check", check_violation, methods=["POST"])
    app.add_api_route("/api/v1/_test/forbidden", forbidden_insert, methods=["POST"])


def _assert_error_shape(response: httpx.Response, status: int, code: str) -> dict:
    assert response.status_code == status, response.text
    body = response.json()
    assert set(body) == {"error"}
    error = body["error"]
    assert set(error) == {"code", "message", "detail", "request_id"}
    assert error["code"] == code
    assert error["message"]
    assert error["request_id"] == response.headers["X-Request-ID"]
    uuid.UUID(error["request_id"])
    return error


async def test_db_errors_map_to_http(app: FastAPI, client: httpx.AsyncClient) -> None:
    _add_test_routes(app)

    _assert_error_shape(await client.post("/api/v1/_test/unique"), 409, "conflict")

    error = _assert_error_shape(await client.post("/api/v1/_test/check"), 422, "rule_violation")
    assert "check constraint" in error["message"]

    _assert_error_shape(await client.post("/api/v1/_test/forbidden"), 403, "forbidden")


async def test_unknown_route_is_404(client: httpx.AsyncClient) -> None:
    _assert_error_shape(await client.get("/api/v1/no-such-route"), 404, "not_found")
