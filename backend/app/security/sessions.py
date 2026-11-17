"""Session tokens, the session cookie and the session functions of the database.

A token is secrets.token_urlsafe(32). Only its SHA-256 (64 lowercase hex characters)
is stored, in hr.user_sessions.token_hash. Browsers carry the token in an HttpOnly,
SameSite=Strict cookie without Max-Age (it ends with the browser session); API clients
send 'Authorization: Bearer <token>'. A Bearer header wins over the cookie.
"""

import hashlib
import re
import secrets
import uuid
from typing import Any, Literal, LiteralString

from fastapi import Request, Response
from psycopg import AsyncConnection

from app.config import Settings

TOKEN_BYTES = 32
# token_urlsafe(32) is 43 characters; anything far from that shape is not ours.
_TOKEN_SHAPE = re.compile(r"^[A-Za-z0-9_-]{32,128}$")

TokenSource = Literal["cookie", "bearer"]

_START: LiteralString = "SELECT hr.start_session(%s, %s, %s, %s)"
_END: LiteralString = "SELECT hr.end_session(%s, %s)"
# The signed-in user's other open sessions (RLS: user_sessions UPDATE own rows only).
_END_OTHERS: LiteralString = (
    "UPDATE hr.user_sessions SET ended_at = now(), end_reason = %s"
    " WHERE user_id = hr.current_user_id() AND ended_at IS NULL AND id <> %s"
)


def new_token() -> str:
    return secrets.token_urlsafe(TOKEN_BYTES)


def token_hash(token: str) -> str:
    """SHA-256 of the token, hex (what the database stores and looks up)."""
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def bearer_token(authorization: str | None) -> str | None:
    """The token of an 'Authorization: Bearer <token>' header, else None."""
    if not authorization:
        return None
    scheme, _, value = authorization.partition(" ")
    if scheme.lower() != "bearer":
        return None
    return value.strip() or None


def read_token(request: Request, cookie_name: str) -> tuple[str, TokenSource] | None:
    """The session token of the request and where it came from, or None."""
    token = bearer_token(request.headers.get("authorization"))
    source: TokenSource = "bearer"
    if token is None:
        token = request.cookies.get(cookie_name)
        source = "cookie"
    if not token or not _TOKEN_SHAPE.match(token):
        return None
    return token, source


def set_session_cookie(response: Response, settings: Settings, token: str) -> None:
    # No max_age / expires: a browser-session cookie.
    response.set_cookie(
        settings.cookie_name,
        token,
        path="/",
        secure=bool(settings.cookie_secure),
        httponly=True,
        samesite="strict",
    )


def clear_session_cookie(response: Response, settings: Settings) -> None:
    response.delete_cookie(
        settings.cookie_name,
        path="/",
        secure=bool(settings.cookie_secure),
        httponly=True,
        samesite="strict",
    )


async def start_session(
    conn: AsyncConnection[Any], user_id: uuid.UUID, token: str, client_ip: str, user_agent: str | None
) -> uuid.UUID:
    async with conn.cursor() as cur:
        await cur.execute(_START, (user_id, token_hash(token), client_ip, user_agent))
        row = await cur.fetchone()
    assert row is not None  # noqa: S101 - the function always returns an id or raises
    return row[0]


async def end_session(conn: AsyncConnection[Any], hashed_token: str, reason: str) -> None:
    await conn.execute(_END, (hashed_token, reason))


async def end_other_sessions(conn: AsyncConnection[Any], keep_session_id: uuid.UUID, reason: str) -> int:
    """Ends every open session of the signed-in user except keep_session_id (after a
    password change, the session it was made from stays open). Returns how many ended."""
    async with conn.cursor() as cur:
        await cur.execute(_END_OTHERS, (reason, keep_session_id))
        return cur.rowcount
