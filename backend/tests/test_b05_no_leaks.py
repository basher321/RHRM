"""b05: a forced internal error returns 500 with a generic message and no SQL text; the log
line has the request_id and no secret."""

import json

import httpx
from fastapi import FastAPI

from app.context import CtxDep
from app.db import DbDep, fetch_val
from app.errors import GENERIC_MESSAGE

LEAKED_PASSWORD = "LeakedDummyPass99"
LONG_NUMBER = "1234567890123"


def _add_test_routes(app: FastAPI) -> None:
    async def python_error() -> dict[str, str]:
        raise RuntimeError(
            f"boom postgresql://rakub_app:{LEAKED_PASSWORD}@db.example/rakub nid={LONG_NUMBER}"
        )

    async def unmapped_db_error(ctx: CtxDep, db: DbDep) -> dict[str, str]:
        async with db.transaction(ctx) as conn:
            await fetch_val(conn, "SELECT * FROM hr.no_such_table_b05")
        return {"status": "unexpected"}

    app.add_api_route("/api/v1/_test/python-error", python_error, methods=["GET"])
    app.add_api_route("/api/v1/_test/db-error", unmapped_db_error, methods=["GET"])


async def test_internal_errors_do_not_leak(
    app: FastAPI, client: httpx.AsyncClient, log_lines: list[str]
) -> None:
    _add_test_routes(app)

    for path in ("/api/v1/_test/python-error", "/api/v1/_test/db-error"):
        log_lines.clear()
        response = await client.get(path)
        assert response.status_code == 500
        error = response.json()["error"]
        request_id = response.headers["X-Request-ID"]
        assert error["code"] == "internal_error"
        assert error["message"] == GENERIC_MESSAGE
        assert error["request_id"] == request_id
        assert error["detail"] is None
        for leak in ("SELECT", "no_such_table", LEAKED_PASSWORD, LONG_NUMBER, "Traceback"):
            assert leak not in response.text

        entries = [json.loads(line) for line in log_lines]
        error_lines = [e for e in entries if e.get("error_code") == "internal_error"]
        assert error_lines, f"no error log line for {path}"
        assert all(e["request_id"] == request_id for e in error_lines)
        whole_log = "\n".join(log_lines)
        assert LEAKED_PASSWORD not in whole_log
        assert LONG_NUMBER not in whole_log
