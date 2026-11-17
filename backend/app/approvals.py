"""Maker-checker (spec 32 F): the handler registry and the approve / reject / cancel logic.

Every create / edit / deactivate in the administration APIs goes through
run_or_request(). When an active rule in hr.approval_rules covers the resource and
action (requires_approval = true), the change is not applied: an hr.approval_requests
row is stored with payload {"handler": name, "args": {...}} and the API answers 202
{approval_request_id, status: 'pending'}. Otherwise the handler runs at once.

Handlers are plain service functions registered by name with the pydantic model of
their arguments:

    @handler("offices.create", OfficeCreate)
    async def create_office(conn, args: OfficeCreate) -> dict: ...

approve() runs, inside the request's single transaction and therefore as the checker:
  1. lock the request (RLS hides requests the user may not see -> 404),
  2. refuse when it is decided (409), when the checker is the maker (403), or when the
     checker holds neither an approver role of a rule for this resource and action nor
     super_admin (403),
  3. UPDATE status 'approved' - the step-04 guard trigger checks approve permission,
     office scope and amount, and sets decided_at,
  4. run the handler with the stored arguments on the same connection.
If anything raises, the whole transaction - decision and change - is rolled back, the
response carries the error and the request stays 'pending'.
"""

import uuid
from collections.abc import Awaitable, Callable
from dataclasses import dataclass
from typing import Any, LiteralString

from fastapi.encoders import jsonable_encoder
from fastapi.responses import JSONResponse
from psycopg import AsyncConnection
from psycopg.types.json import Jsonb
from pydantic import BaseModel, ValidationError

from app.db import fetch_one, fetch_val
from app.errors import AppError
from app.security.deps import AuthContext

HandlerFn = Callable[[AsyncConnection[Any], Any], Awaitable[Any]]


@dataclass(frozen=True, slots=True)
class Handler:
    name: str
    model: type[BaseModel]
    fn: HandlerFn


HANDLERS: dict[str, Handler] = {}


def handler(name: str, model: type[BaseModel]) -> Callable[[HandlerFn], HandlerFn]:
    """Registers a service function as an approval handler."""

    def register(fn: HandlerFn) -> HandlerFn:
        if name in HANDLERS:
            raise RuntimeError(f"approval handler {name!r} registered twice")
        HANDLERS[name] = Handler(name, model, fn)
        return fn

    return register


_RULE_APPLIES: LiteralString = (
    "SELECT EXISTS (SELECT 1 FROM hr.approval_rules ar"
    " JOIN hr.resources r ON r.id = ar.resource_id"
    " WHERE r.resource_code = %s AND ar.action = %s AND ar.requires_approval)"
)
_INSERT_REQUEST: LiteralString = (
    "INSERT INTO hr.approval_requests"
    " (resource_id, action, record_id, payload, amount_poisha, office_id, maker_user_id)"
    " SELECT r.id, %s, %s, %s, %s, %s, hr.current_user_id()"
    " FROM hr.resources r WHERE r.resource_code = %s"
    " RETURNING id"
)
_LOCK_REQUEST: LiteralString = (
    "SELECT ar.id, ar.resource_id, ar.action, ar.payload, ar.status, ar.maker_user_id,"
    " r.resource_code"
    " FROM hr.approval_requests ar JOIN hr.resources r ON r.id = ar.resource_id"
    " WHERE ar.id = %s FOR UPDATE OF ar"
)
_IS_APPROVER: LiteralString = (
    "SELECT hr.holds_role((SELECT id FROM hr.roles WHERE role_code = 'super_admin'))"
    " OR EXISTS (SELECT 1 FROM hr.approval_rules ar"
    " WHERE ar.resource_id = %s AND ar.action = %s AND hr.holds_role(ar.approver_role_id))"
)
_DECIDE: LiteralString = (
    "UPDATE hr.approval_requests"
    " SET status = %s, checker_user_id = hr.current_user_id(), decision_note = %s"
    " WHERE id = %s"
)
_CANCEL: LiteralString = "UPDATE hr.approval_requests SET status = 'cancelled' WHERE id = %s"


def respond(result: Any, status_code: int = 200) -> JSONResponse:
    return JSONResponse(jsonable_encoder(result), status_code=status_code)


async def rule_applies(conn: AsyncConnection[Any], resource_code: str, action: str) -> bool:
    return bool(await fetch_val(conn, _RULE_APPLIES, (resource_code, action)))


async def run_or_request(
    auth: AuthContext,
    resource_code: str,
    action: str,
    name: str,
    args: BaseModel,
    *,
    record_id: uuid.UUID | None = None,
    office_id: uuid.UUID | None = None,
    amount_poisha: int | None = None,
    status_code: int = 200,
) -> JSONResponse:
    """Applies the change now (status_code) or files it for approval (202)."""
    if action not in ("create", "edit", "deactivate"):
        raise ValueError(f"run_or_request(): unknown action {action!r}")
    entry = HANDLERS[name]
    if not isinstance(args, entry.model):
        raise TypeError(f"handler {name!r} expects {entry.model.__name__}")

    if not await rule_applies(auth.conn, resource_code, action):
        return respond(await entry.fn(auth.conn, args), status_code)

    payload = {"handler": name, "args": args.model_dump(mode="json")}
    request_id = await fetch_val(
        auth.conn,
        _INSERT_REQUEST,
        (action, record_id, Jsonb(payload), amount_poisha, office_id, resource_code),
    )
    return respond({"approval_request_id": request_id, "status": "pending"}, 202)


async def _locked(auth: AuthContext, request_id: uuid.UUID) -> dict[str, Any]:
    row = await fetch_one(auth.conn, _LOCK_REQUEST, (request_id,))
    if row is None:
        raise AppError(404, "not_found", "The approval request was not found.")
    if row["status"] != "pending":
        raise AppError(
            409,
            "already_decided",
            f"The approval request is already {row['status']}.",
            {"status": row["status"]},
        )
    return row


async def _check_checker(auth: AuthContext, row: dict[str, Any]) -> None:
    if row["maker_user_id"] == auth.user_id:
        raise AppError(403, "maker_cannot_decide", "You cannot decide your own request.")
    if not await fetch_val(auth.conn, _IS_APPROVER, (row["resource_id"], row["action"])):
        raise AppError(
            403,
            "not_an_approver",
            "You do not hold an approver role for this kind of request.",
            {"resource": row["resource_code"], "action": row["action"]},
        )


async def approve(auth: AuthContext, request_id: uuid.UUID, note: str | None) -> dict[str, Any]:
    row = await _locked(auth, request_id)
    await _check_checker(auth, row)
    await auth.conn.execute(_DECIDE, ("approved", note, request_id))

    payload = row["payload"] or {}
    entry = HANDLERS.get(payload.get("handler", ""))
    if entry is None:
        raise AppError(
            422, "unknown_handler", "The request names no known change.", {"handler": payload.get("handler")}
        )
    try:
        args = entry.model.model_validate(payload.get("args") or {})
    except ValidationError as exc:
        raise AppError(
            422,
            "invalid_request_payload",
            "The stored request is no longer valid.",
            exc.errors(include_url=False, include_context=False, include_input=False),
        ) from None
    result = await entry.fn(auth.conn, args)
    return {"approval_request_id": request_id, "status": "approved", "result": result}


async def reject(auth: AuthContext, request_id: uuid.UUID, note: str) -> dict[str, Any]:
    row = await _locked(auth, request_id)
    await _check_checker(auth, row)
    await auth.conn.execute(_DECIDE, ("rejected", note, request_id))
    return {"approval_request_id": request_id, "status": "rejected"}


async def cancel(auth: AuthContext, request_id: uuid.UUID) -> dict[str, Any]:
    row = await _locked(auth, request_id)
    if row["maker_user_id"] != auth.user_id:
        raise AppError(403, "not_the_maker", "Only the maker may cancel a request.")
    await auth.conn.execute(_CANCEL, (request_id,))
    return {"approval_request_id": request_id, "status": "cancelled"}
