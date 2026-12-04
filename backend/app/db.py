"""Database access: one async pool, one transaction per request, parameterised SQL only.

Every request uses exactly one connection and one transaction. At its start the user
context is set with set_config(name, value, true): 'true' makes each value local to the
transaction, so PostgreSQL itself discards it at COMMIT or ROLLBACK. When the
connection goes back to the pool, RESET ALL runs as a second guard. Automatic prepared
statements are switched off (prepare_threshold=None) so nothing is cached on a
connection across requests.

Signed-in requests use session_transaction(): inside the same transaction it calls
hr.resolve_session(token hash) and sets app.user_id, so RLS and the audit trail see the
user for every statement of the request. When the session is unknown or has just been
ended (timeout, expired, forced), the transaction is committed - so the ending is
kept - and NotAuthenticatedError (401) is raised.
"""

from collections.abc import AsyncIterator, Mapping, Sequence
from contextlib import asynccontextmanager
from typing import Annotated, Any, LiteralString

from fastapi import Depends, Request
from psycopg import AsyncConnection
from psycopg.rows import dict_row
from psycopg_pool import AsyncConnectionPool

from app.config import Settings
from app.context import RequestContext
from app.errors import AppError

Params = Sequence[Any] | Mapping[str, Any] | None

_SET_CONTEXT: LiteralString = (
    "SELECT set_config('app.user_id', %s, true),"
    " set_config('app.client_ip', %s, true),"
    " set_config('app.request_id', %s, true)"
)
_SET_ENC_KEY: LiteralString = "SELECT set_config('app.enc_key', %s, true)"
_SET_USER: LiteralString = "SELECT set_config('app.user_id', %s, true)"
_RESOLVE_SESSION: LiteralString = (
    "SELECT session_id, user_id, status, must_change_password, password_expired,"
    " idle_expires_at, absolute_expires_at"
    " FROM hr.resolve_session(%s)"
)


class EncKeyNotConfiguredError(AppError):
    def __init__(self) -> None:
        super().__init__(500, "enc_key_not_configured", "The encryption key is not configured")


class NotAuthenticatedError(AppError):
    def __init__(self) -> None:
        super().__init__(401, "not_authenticated", "Sign in to continue.")


async def _reset_connection(conn: AsyncConnection[Any]) -> None:
    """Runs when a connection returns to the pool: drop any session setting."""
    await conn.execute("RESET ALL")


class Database:
    def __init__(self, settings: Settings) -> None:
        self._settings = settings
        timeout_ms = int(settings.db_statement_timeout_ms)
        self.pool = AsyncConnectionPool(
            conninfo=settings.db_dsn.get_secret_value(),
            min_size=settings.db_pool_min,
            max_size=settings.db_pool_max,
            kwargs={
                "application_name": "rakub-backend",
                "options": f"-c TimeZone=Asia/Dhaka -c statement_timeout={timeout_ms}",
                "autocommit": True,  # transactions are opened explicitly below
                "prepare_threshold": None,  # no server-side prepared statements
            },
            reset=_reset_connection,
            open=False,
            name="rakub",
        )

    async def open(self) -> None:
        # wait=False: the app starts even when the database is down; /health/ready says so.
        await self.pool.open(wait=False)

    async def close(self) -> None:
        await self.pool.close()

    @asynccontextmanager
    async def _connection(self) -> AsyncIterator[AsyncConnection[Any]]:
        """A connection for one request (tests override this to share one connection)."""
        async with self.pool.connection() as conn:
            yield conn

    @asynccontextmanager
    async def connection(self) -> AsyncIterator[AsyncConnection[Any]]:
        """A pooled connection for work outside a request (spec 42: a job started from the
        API runs its own transactions on it after the response)."""
        async with self._connection() as conn:
            yield conn

    @asynccontextmanager
    async def transaction(
        self, ctx: RequestContext, need_enc_key: bool = False
    ) -> AsyncIterator[AsyncConnection[Any]]:
        """BEGIN; set the request context locally; yield; COMMIT, or ROLLBACK on any exception."""
        enc_key: str | None = None
        if need_enc_key:
            if self._settings.enc_key is None:
                raise EncKeyNotConfiguredError()
            enc_key = self._settings.enc_key.get_secret_value()

        async with self._connection() as conn, conn.transaction():
            await conn.execute(
                _SET_CONTEXT,
                (str(ctx.user_id) if ctx.user_id else "", ctx.client_ip, ctx.request_id),
            )
            if enc_key is not None:
                await conn.execute(_SET_ENC_KEY, (enc_key,))
            yield conn

    @asynccontextmanager
    async def session_transaction(
        self, ctx: RequestContext, token_hash: str, need_enc_key: bool = False
    ) -> AsyncIterator[tuple[AsyncConnection[Any], dict[str, Any]]]:
        """transaction() for a signed-in request: yields (connection, hr.resolve_session row)
        with app.user_id set; raises NotAuthenticatedError after committing when there is no
        open session for token_hash."""
        async with self.transaction(ctx, need_enc_key) as conn:
            session = await fetch_one(conn, _RESOLVE_SESSION, (token_hash,))
            if session is not None:
                await set_user(conn, session["user_id"])
                yield conn, session
                return
        raise NotAuthenticatedError()


async def set_user(conn: AsyncConnection[Any], user_id: Any) -> None:
    """Sets app.user_id for the rest of the current transaction."""
    await conn.execute(_SET_USER, (str(user_id),))


async def fetch_one(
    conn: AsyncConnection[Any], query: LiteralString, params: Params = None
) -> dict[str, Any] | None:
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, params)
        return await cur.fetchone()


async def fetch_all(
    conn: AsyncConnection[Any], query: LiteralString, params: Params = None
) -> list[dict[str, Any]]:
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, params)
        return await cur.fetchall()


async def fetch_val(conn: AsyncConnection[Any], query: LiteralString, params: Params = None) -> Any:
    async with conn.cursor() as cur:
        await cur.execute(query, params)
        row = await cur.fetchone()
        return row[0] if row else None


async def execute(conn: AsyncConnection[Any], query: LiteralString, params: Params = None) -> int:
    async with conn.cursor() as cur:
        await cur.execute(query, params)
        return cur.rowcount


LONG_STATEMENT_MAX_MS = 300_000


async def long_statement(conn: AsyncConnection[Any], timeout_ms: int = LONG_STATEMENT_MAX_MS) -> None:
    """Raises the statement timeout for the rest of this transaction only (spec 39: long
    payroll operations); capped at 300 000 ms. Other requests keep the normal timeout."""
    ms = max(1, min(int(timeout_ms), LONG_STATEMENT_MAX_MS))
    await conn.execute("SELECT set_config('statement_timeout', %s, true)", (str(ms),))


def get_db(request: Request) -> Database:
    return request.app.state.db


DbDep = Annotated[Database, Depends(get_db)]
