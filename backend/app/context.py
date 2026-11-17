"""Request context: one per request, carried into PostgreSQL by db.transaction().

The middleware creates the context, puts it on request.state.ctx, returns X-Request-ID
on every response, turns any unhandled exception into a generic 500 error and writes
one JSON log line per request.
"""

import logging
import time
import uuid
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Annotated

from fastapi import Depends, Request
from starlette.datastructures import Headers, MutableHeaders
from starlette.types import ASGIApp, Message, Receive, Scope, Send

from app.errors import internal_error_payload
from app.renderers import render

request_log = logging.getLogger("rakub.request")
error_log = logging.getLogger("rakub.error")


@dataclass(frozen=True, slots=True)
class RequestContext:
    request_id: str
    user_id: uuid.UUID | None
    client_ip: str
    started_at: datetime


def parse_request_id(header: str | None) -> str:
    """A valid UUID from X-Request-ID is kept (in canonical form); anything else is replaced."""
    candidate = (header or "").strip()
    if not candidate or len(candidate) > 64:
        return str(uuid.uuid4())
    try:
        return str(uuid.UUID(candidate))
    except ValueError:
        return str(uuid.uuid4())


def get_ctx(request: Request) -> RequestContext:
    return request.state.ctx


CtxDep = Annotated[RequestContext, Depends(get_ctx)]


class RequestContextMiddleware:
    """Outermost application middleware (pure ASGI)."""

    def __init__(self, app: ASGIApp) -> None:
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        headers = Headers(scope=scope)
        client = scope.get("client")
        ctx = RequestContext(
            request_id=parse_request_id(headers.get("x-request-id")),
            user_id=None,  # step 30: no authentication yet
            client_ip=client[0] if client else "",
            started_at=datetime.now(UTC),
        )
        state = scope.setdefault("state", {})
        state["ctx"] = ctx

        response_status = {"code": 500, "started": False}

        async def send_with_request_id(message: Message) -> None:
            if message["type"] == "http.response.start":
                response_status["code"] = message["status"]
                response_status["started"] = True
                MutableHeaders(scope=message)["X-Request-ID"] = ctx.request_id
            await send(message)

        started = time.perf_counter()
        try:
            await self.app(scope, receive, send_with_request_id)
        except Exception as exc:  # every unhandled error ends here
            state["error_code"] = "internal_error"
            state["exception_type"] = type(exc).__name__
            error_log.error(
                "unhandled error",
                exc_info=exc,
                extra={
                    "request_id": ctx.request_id,
                    "error_code": "internal_error",
                    "exception_type": type(exc).__name__,
                },
            )
            if not response_status["started"]:
                response = render(
                    internal_error_payload(ctx.request_id), 500, headers.get("accept")
                )
                await response(scope, receive, send_with_request_id)
        finally:
            duration_ms = round((time.perf_counter() - started) * 1000, 2)
            code = response_status["code"]
            extra = {
                "request_id": ctx.request_id,
                "user_id": str(ctx.user_id) if ctx.user_id else None,
                "method": scope.get("method"),
                "path": scope.get("path"),
                "status": code,
                "duration_ms": duration_ms,
                "client_ip": ctx.client_ip,
            }
            if state.get("error_code"):
                extra["error_code"] = state["error_code"]
                extra["exception_type"] = state.get("exception_type")
            level = logging.ERROR if code >= 500 else logging.WARNING if code >= 400 else logging.INFO
            request_log.log(level, "request", extra=extra)
