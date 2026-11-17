"""FastAPI dependencies for signed-in requests.

  SessionDep      - any open session, even one that must change its password. Only for
                    GET /auth/me, GET /auth/session, POST /auth/change-password and
                    POST /auth/logout.
  CurrentUserDep  - an open session whose password needs no change; otherwise 403
                    'password_change_required'. Every other protected endpoint uses this
                    (directly or through require()).
  require(resource_code, action) - CurrentUserDep plus hr.has_permission; 403 'forbidden'.
  field_access(auth, resource_code, field) - 'hidden' | 'read' | 'edit' (hr.field_access).

The session dependency owns the request's single transaction
(Database.session_transaction): routes run their SQL on auth.conn, with app.user_id set,
so RLS and the audit trail apply. scope="function" makes the transaction commit (or roll
back on any error) before the response is sent.
"""

import uuid
from collections.abc import AsyncIterator, Awaitable, Callable
from dataclasses import dataclass
from datetime import datetime
from typing import Annotated, Any, Literal

from fastapi import Depends, Request
from psycopg import AsyncConnection

from app.context import CtxDep
from app.db import DbDep, NotAuthenticatedError, fetch_val
from app.errors import AppError
from app.security.sessions import TokenSource, read_token, token_hash

ACTIONS = frozenset({"view", "create", "edit", "approve", "export"})
FieldAccess = Literal["hidden", "read", "edit"]


@dataclass(frozen=True, slots=True)
class AuthContext:
    """The signed-in user of a request and the request's transaction."""

    conn: AsyncConnection[Any]
    user_id: uuid.UUID
    session_id: uuid.UUID
    token_hash: str
    source: TokenSource
    must_change_password: bool
    password_expired: bool
    idle_expires_at: datetime
    absolute_expires_at: datetime


async def _session(request: Request, ctx: CtxDep, db: DbDep) -> AsyncIterator[AuthContext]:
    found = read_token(request, request.app.state.settings.cookie_name)
    if found is None:
        raise NotAuthenticatedError()
    token, source = found
    hashed = token_hash(token)
    async with db.session_transaction(ctx, hashed) as (conn, row):
        yield AuthContext(
            conn=conn,
            user_id=row["user_id"],
            session_id=row["session_id"],
            token_hash=hashed,
            source=source,
            must_change_password=row["must_change_password"],
            password_expired=row["password_expired"],
            idle_expires_at=row["idle_expires_at"],
            absolute_expires_at=row["absolute_expires_at"],
        )


SessionDep = Annotated[AuthContext, Depends(_session, scope="function")]


async def _current_user(auth: SessionDep) -> AuthContext:
    if auth.must_change_password or auth.password_expired:
        raise AppError(
            403,
            "password_change_required",
            "Change your password before continuing.",
            {"must_change_password": auth.must_change_password, "password_expired": auth.password_expired},
        )
    return auth


CurrentUserDep = Annotated[AuthContext, Depends(_current_user)]


def require(resource_code: str, action: str) -> Callable[..., Awaitable[AuthContext]]:
    """A dependency: the current user, who must hold `action` on `resource_code`."""
    if action not in ACTIONS:
        raise ValueError(f"require(): unknown action {action!r}")

    async def dependency(auth: CurrentUserDep) -> AuthContext:
        allowed = await fetch_val(auth.conn, "SELECT hr.has_permission(%s, %s)", (resource_code, action))
        if not allowed:
            raise AppError(
                403,
                "forbidden",
                f"You do not have '{action}' permission on '{resource_code}'.",
                {"resource": resource_code, "action": action},
            )
        return auth

    dependency.__name__ = f"require_{resource_code}_{action}"
    return dependency


async def field_access(auth: AuthContext, resource_code: str, field: str) -> FieldAccess:
    """How the current user may see `field` of `resource_code`: drop 'hidden' fields from
    responses and refuse changes to fields that are not 'edit'."""
    access = await fetch_val(auth.conn, "SELECT hr.field_access(%s, %s)", (resource_code, field))
    if access not in ("hidden", "read", "edit"):
        return "hidden"
    return access
