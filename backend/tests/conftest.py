"""Shared fixtures. Tests connect as rakub_app (RAKUB_TEST_DB_DSN) and leave no data behind."""

import asyncio
import logging
import sys
import uuid
from collections.abc import AsyncIterator, Iterator
from contextlib import asynccontextmanager
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import Any

import httpx
import pytest
from fastapi import FastAPI
from psycopg import AsyncConnection
from pydantic import SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict

from app.config import ENV_FILES, ENV_PREFIX, Settings
from app.context import RequestContext
from app.db import Database, fetch_val, set_user
from app.logging_setup import JsonFormatter, SecretMaskingFilter
from app.main import create_app
from app.security.passwords import hash_password

# psycopg's async driver cannot use Windows' default ProactorEventLoop.
if sys.platform == "win32":
    asyncio.set_event_loop_policy(asyncio.WindowsSelectorEventLoopPolicy())

# Dummy values used only inside the tests (never real secrets).
TEST_ENC_KEY = "test-only-encryption-key-not-a-secret-0123456789"
TEST_SESSION_SECRET = "test-only-session-secret-not-a-secret-0123456789"
COOKIE = "rakub_session"
API = {"X-Client-Type": "api"}
SELF_SERVICE = (("employee_self_service", "own_record", None),)


class _TestEnv(BaseSettings):
    model_config = SettingsConfigDict(env_prefix=ENV_PREFIX, env_file=ENV_FILES, extra="ignore")
    test_db_dsn: SecretStr | None = None


def make_context(user_id: uuid.UUID | None = None) -> RequestContext:
    return RequestContext(
        request_id=str(uuid.uuid4()),
        user_id=user_id,
        client_ip="127.0.0.1",
        started_at=datetime.now(UTC),
    )


@pytest.fixture
def settings() -> Settings:
    """Settings for env 'test'; the DSN comes from RAKUB_TEST_DB_DSN (as rakub_app)."""
    dsn = _TestEnv().test_db_dsn
    if dsn is None:
        pytest.fail("RAKUB_TEST_DB_DSN is not set (see backend/.env.example)")
    return Settings(
        _env_file=None,  # type: ignore[call-arg]
        env="test",
        db_dsn=dsn,
        enc_key=SecretStr(TEST_ENC_KEY),
        session_secret=SecretStr(TEST_SESSION_SECRET),
        cookie_secure=False,
        db_pool_min=1,
        db_pool_max=4,
        cors_origins=[],
        log_level="INFO",
    )


@pytest.fixture
async def db(settings: Settings) -> AsyncIterator[Database]:
    database = Database(settings)
    await database.open()
    await database.pool.wait(timeout=10)
    try:
        yield database
    finally:
        await database.close()


class _Rollback(Exception):
    """Raised at teardown so the transaction always rolls back."""


@pytest.fixture
async def tx(db: Database) -> AsyncIterator[AsyncConnection[Any]]:
    """A connection inside db.transaction() that is always rolled back."""
    try:
        async with db.transaction(make_context()) as conn:
            yield conn
            raise _Rollback
    except _Rollback:
        pass


@pytest.fixture
async def app(settings: Settings) -> AsyncIterator[FastAPI]:
    """The application with its lifespan (pool open / close) running."""
    application = create_app(settings)
    async with application.router.lifespan_context(application):
        yield application


@pytest.fixture
async def client(app: FastAPI) -> AsyncIterator[httpx.AsyncClient]:
    transport = httpx.ASGITransport(app=app)
    async with httpx.AsyncClient(transport=transport, base_url="http://test") as http:
        yield http


class _SharedConnectionDatabase(Database):
    """Every request transaction becomes a savepoint on one connection whose outer
    transaction the test rolls back, so the tests leave nothing behind. now() is the
    outer transaction's start time for the whole test."""

    def __init__(self, base: Database, conn: AsyncConnection[Any]) -> None:
        self._settings = base._settings
        self.pool = base.pool
        self._conn = conn

    @asynccontextmanager
    async def _connection(self) -> AsyncIterator[AsyncConnection[Any]]:
        yield self._conn


@dataclass
class AuthEnv:
    """The app with its database calls inside the test's rolled-back transaction."""

    app: FastAPI
    client: httpx.AsyncClient
    conn: AsyncConnection[Any]
    superadmin_id: uuid.UUID


@pytest.fixture
async def auth_env(settings: Settings) -> AsyncIterator[AuthEnv]:
    application = create_app(settings)
    async with application.router.lifespan_context(application):
        base: Database = application.state.db
        await base.pool.wait(timeout=10)
        async with base.pool.connection() as conn, conn.transaction(force_rollback=True):
            await conn.execute(
                "SELECT set_config('app.client_ip', '127.0.0.1', true),"
                " set_config('app.request_id', 'backend-test', true)"
            )
            superadmin = await fetch_val(conn, "SELECT user_id FROM hr.get_login_user('superadmin')")
            if superadmin is None:
                pytest.fail("superadmin not found (run db/tools/migrate.ps1 -Seed)")
            application.state.db = _SharedConnectionDatabase(base, conn)
            # Report jobs wait for reports.drain() and use the shared connection one at a time.
            application.state.reports.hold = True
            transport = httpx.ASGITransport(app=application)
            try:
                async with httpx.AsyncClient(transport=transport, base_url="http://test") as http:
                    yield AuthEnv(application, http, conn, superadmin)
            finally:
                application.state.db = base


async def as_user(conn: AsyncConnection[Any], user_id: uuid.UUID) -> None:
    """Acts as this user for the next direct SQL in the test transaction."""
    await set_user(conn, user_id)


async def make_role(env: AuthEnv, role_code: str, grants: dict[str, tuple[str, ...]]) -> uuid.UUID:
    """A test role with {resource_code: (actions...)}."""
    await as_user(env.conn, env.superadmin_id)
    role_id = await fetch_val(
        env.conn,
        "INSERT INTO hr.roles (role_code, name_en) VALUES (%s, %s) RETURNING id",
        (role_code, role_code.replace("_", " ").title()),
    )
    for resource, actions in grants.items():
        await env.conn.execute(
            "INSERT INTO hr.role_permissions"
            " (role_id, resource_id, can_view, can_create, can_edit, can_approve, can_export)"
            " SELECT %s, id, %s, %s, %s, %s, %s FROM hr.resources WHERE resource_code = %s",
            (role_id, *(a in actions for a in ("view", "create", "edit", "approve", "export")), resource),
        )
    return role_id


async def make_user(
    env: AuthEnv,
    username: str,
    password: str,
    roles: tuple[tuple[str, str, uuid.UUID | None], ...] = (),
    home_office_id: uuid.UUID | None = None,
    must_change_password: bool = False,
) -> uuid.UUID:
    """An active test user; roles are (role_code, scope_kind, scope_office_id)."""
    await as_user(env.conn, env.superadmin_id)
    user_id = await fetch_val(
        env.conn,
        "INSERT INTO hr.app_users (username, display_name, password_hash, password_changed_at,"
        " must_change_password, home_office_id)"
        " VALUES (%s, %s, %s, now(), %s, %s) RETURNING id",
        (
            username,
            username.replace("_", " ").title(),
            hash_password(password),
            must_change_password,
            home_office_id,
        ),
    )
    for role_code, scope_kind, scope_office_id in roles:
        await env.conn.execute(
            "INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id)"
            " SELECT %s, id, %s, %s FROM hr.roles WHERE role_code = %s",
            (user_id, scope_kind, scope_office_id, role_code),
        )
    return user_id


async def make_offices(env: AuthEnv, prefix: str) -> dict[str, uuid.UUID]:
    """A division with zone A (branch A1) and zone B (branch B1)."""
    await as_user(env.conn, env.superadmin_id)
    conn = env.conn
    district = await fetch_val(conn, "SELECT id FROM hr.geo_districts ORDER BY code LIMIT 1")
    head = await fetch_val(
        conn, "SELECT id FROM hr.offices WHERE office_level = 'head_office' AND is_active LIMIT 1"
    )
    if head is None:
        head = await fetch_val(
            conn,
            "INSERT INTO hr.offices (office_code, name_en, office_level)"
            " VALUES (%s, %s, 'head_office') RETURNING id",
            (f"{prefix}-HO", f"{prefix} Head Office"),
        )
    offices: dict[str, uuid.UUID] = {}
    for key, level, parent in (
        ("division", "division", head),
        ("zone_a", "zone", None),
        ("zone_b", "zone", None),
        ("branch_a", "branch", None),
        ("branch_b", "branch", None),
    ):
        parent_id = (
            parent
            or {
                "zone_a": offices.get("division"),
                "zone_b": offices.get("division"),
                "branch_a": offices.get("zone_a"),
                "branch_b": offices.get("zone_b"),
            }[key]
        )
        offices[key] = await fetch_val(
            conn,
            "INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)"
            " VALUES (%s, %s, %s, %s, %s) RETURNING id",
            (f"{prefix}-{key.upper()}", f"{prefix} {key}", level, parent_id, district),
        )
    return offices


async def login(client: httpx.AsyncClient, username: str, password: str, api: bool = False) -> httpx.Response:
    """POST /auth/login; the client's cookie jar is cleared so later calls choose their
    credentials explicitly."""
    response = await client.post(
        "/api/v1/auth/login", json={"username": username, "password": password}, headers=API if api else None
    )
    client.cookies.clear()
    return response


def session_cookie(response: httpx.Response) -> str:
    """The session token from a login response's Set-Cookie header."""
    for header in response.headers.get_list("set-cookie"):
        name, _, rest = header.partition("=")
        if name.strip() == COOKIE:
            return rest.split(";", 1)[0]
    raise AssertionError("no session cookie in the response")


def cookie_auth(response: httpx.Response, with_csrf: bool = True) -> dict[str, str]:
    """Headers that authenticate with the login response's cookie (and its CSRF token)."""
    headers = {"Cookie": f"{COOKIE}={session_cookie(response)}"}
    if with_csrf:
        headers["X-CSRF-Token"] = response.json()["csrf_token"]
    return headers


def bearer(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


@pytest.fixture
def log_lines() -> Iterator[list[str]]:
    """The formatted JSON lines written by the 'rakub' loggers during the test."""
    lines: list[str] = []

    class _Capture(logging.Handler):
        def emit(self, record: logging.LogRecord) -> None:
            lines.append(self.format(record))

    handler = _Capture()
    handler.setFormatter(JsonFormatter())
    handler.addFilter(SecretMaskingFilter())
    logger = logging.getLogger("rakub")
    logger.addHandler(handler)
    try:
        yield lines
    finally:
        logger.removeHandler(handler)


# Spec 32 helpers ------------------------------------------------------------------------

SUPER_ADMIN = (("super_admin", "all_offices", None),)


async def user_headers(
    env: AuthEnv,
    username: str,
    password: str,
    roles: tuple[tuple[str, str, uuid.UUID | None], ...] = (),
    home_office_id: uuid.UUID | None = None,
) -> dict[str, str]:
    """A new active user, signed in with a bearer token; returns the auth headers."""
    await make_user(env, username, password, roles, home_office_id=home_office_id)
    response = await login(env.client, username, password, api=True)
    assert response.status_code == 200, response.text
    return bearer(response.json()["token"])


async def approval_rules_off(env: AuthEnv, resource_code: str) -> None:
    """Switches off every approval rule of a resource inside the test's transaction, so a
    test can check direct changes whatever the seed says."""
    await as_user(env.conn, env.superadmin_id)
    await env.conn.execute(
        "UPDATE hr.approval_rules SET requires_approval = false"
        " WHERE resource_id = (SELECT id FROM hr.resources WHERE resource_code = %s)",
        (resource_code,),
    )


async def approval_rule_on(env: AuthEnv, resource_code: str, action: str, role_code: str) -> None:
    """Makes sure an active rule (resource, action) -> approver role exists in the test."""
    await as_user(env.conn, env.superadmin_id)
    await env.conn.execute(
        "INSERT INTO hr.approval_rules (resource_id, action, requires_approval, approver_role_id)"
        " SELECT res.id, %s, true, r.id FROM hr.resources res, hr.roles r"
        " WHERE res.resource_code = %s AND r.role_code = %s"
        " ON CONFLICT (resource_id, action, approver_role_id) DO UPDATE SET requires_approval = true",
        (action, resource_code, role_code),
    )
