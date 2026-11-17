"""The standard error format and the mapping of PostgreSQL errors to HTTP.

Every error body is {"error": {"code", "message", "detail", "request_id"}}. Errors never
include SQL text, stack traces, DSNs or secret values; unexpected errors are logged
with the request_id and answered with a generic message.
"""

import logging
from typing import Any

import psycopg
from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from starlette.exceptions import HTTPException as StarletteHTTPException
from starlette.responses import JSONResponse

error_log = logging.getLogger("rakub.error")

GENERIC_MESSAGE = "An unexpected error occurred. Quote the request_id when reporting it."
TIMEOUT_MESSAGE = "The request took too long and was cancelled."

# SQLSTATEs answered with 422 'rule_violation' and the database's own message; class 22
# (data exceptions) is matched by prefix.
_RULE_STATES = frozenset({"23514", "23P01", "23502", "P0001"})

_HTTP_CODES = {404: "not_found", 405: "method_not_allowed"}


class AppError(Exception):
    """An error the backend raises on purpose, with its HTTP status and code."""

    def __init__(self, status: int, code: str, message: str, detail: Any = None) -> None:
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message
        self.detail = detail


def error_payload(code: str, message: str, detail: Any, request_id: str) -> dict[str, Any]:
    return {"error": {"code": code, "message": message, "detail": detail, "request_id": request_id}}


def internal_error_payload(request_id: str) -> dict[str, Any]:
    return error_payload("internal_error", GENERIC_MESSAGE, None, request_id)


def _request_id(request: Request) -> str:
    ctx = getattr(request.state, "ctx", None)
    return ctx.request_id if ctx is not None else ""


def error_response(
    request: Request,
    status: int,
    code: str,
    message: str,
    detail: Any = None,
    exception_type: str | None = None,
) -> JSONResponse:
    """A JSON error body; the renderer middleware turns it into XML when asked."""
    request.state.error_code = code
    request.state.exception_type = exception_type
    return JSONResponse(error_payload(code, message, detail, _request_id(request)), status_code=status)


def map_db_error(exc: psycopg.Error) -> tuple[int, str, str]:
    """(HTTP status, error code, message) for a PostgreSQL error."""
    state = exc.sqlstate or ""
    primary = exc.diag.message_primary or "The database rejected the request."
    if state == "42501":  # insufficient_privilege, including row-level security violations
        return 403, "forbidden", primary
    if state in ("23505", "23503"):  # unique / foreign key violation
        return 409, "conflict", primary
    if state in _RULE_STATES or state.startswith("22"):
        return 422, "rule_violation", primary
    if state == "57014":  # query_canceled (statement timeout)
        return 503, "timeout", TIMEOUT_MESSAGE
    return 500, "internal_error", GENERIC_MESSAGE


async def _db_error_handler(request: Request, exc: psycopg.Error) -> JSONResponse:
    status, code, message = map_db_error(exc)
    if status >= 500:
        error_log.error(
            "database error",
            exc_info=exc,
            extra={
                "request_id": _request_id(request),
                "error_code": code,
                "exception_type": type(exc).__name__,
            },
        )
    return error_response(request, status, code, message, None, type(exc).__name__)


async def _app_error_handler(request: Request, exc: AppError) -> JSONResponse:
    if exc.status >= 500:
        error_log.error(
            "application error",
            extra={
                "request_id": _request_id(request),
                "error_code": exc.code,
                "exception_type": type(exc).__name__,
            },
        )
    return error_response(request, exc.status, exc.code, exc.message, exc.detail, type(exc).__name__)


async def _validation_error_handler(request: Request, exc: RequestValidationError) -> JSONResponse:
    detail = [
        {"loc": list(err.get("loc", ())), "message": err.get("msg", ""), "type": err.get("type", "")}
        for err in exc.errors()
    ]
    return error_response(
        request, 422, "invalid_input", "The request is not valid.", detail, type(exc).__name__
    )


async def _http_error_handler(request: Request, exc: StarletteHTTPException) -> JSONResponse:
    code = _HTTP_CODES.get(exc.status_code, "http_error")
    message = "The requested resource was not found." if exc.status_code == 404 else str(exc.detail)
    return error_response(request, exc.status_code, code, message, None, type(exc).__name__)


def register_error_handlers(app: FastAPI) -> None:
    # Each handler receives only the exception class it is registered for.
    app.add_exception_handler(psycopg.Error, _db_error_handler)  # type: ignore[arg-type]
    app.add_exception_handler(AppError, _app_error_handler)  # type: ignore[arg-type]
    app.add_exception_handler(RequestValidationError, _validation_error_handler)  # type: ignore[arg-type]
    app.add_exception_handler(StarletteHTTPException, _http_error_handler)  # type: ignore[arg-type]
