"""User administration (spec 32 H). Reset and unlock stay in routers/users_admin.py.

Row-level security on hr.app_users and hr.user_roles (specs/04) limits every read and
write to users whose home office is in the caller's scope, and refuses a role or scope
wider than the caller's own unless the caller is super_admin; the API passes those
errors through (403).
"""

from typing import Any, LiteralString

from psycopg import AsyncConnection, sql
from starlette.concurrency import run_in_threadpool

from app.approvals import handler
from app.db import fetch_one, fetch_val
from app.errors import AppError
from app.listing import F, ListSpec, subquery, table
from app.schemas.common import UpdateArgs
from app.schemas.users import EndRoleArgs, RoleAssignArgs, UserCreate
from app.security.passwords import generate_temporary, hash_password
from app.services.common import one_or_404
from app.updating import apply_update, with_version

USERS = ListSpec(
    source=table("hr", "v_users_with_roles"),
    fields={
        "username": F("username", "text", sortable=True),
        "name": F("display_name", "text", sortable=True),
        "status": F("status", "text", sortable=True),
        "office": F("home_office_id", "uuid"),
        "system": F("is_system", "bool"),
        "last_login": F("last_login_at", "date", sortable=True, timestamp=True),
    },
    text_columns=("username", "display_name", "email"),
    default_sort="username",
)
USER_EDITABLE = frozenset(
    {"display_name", "email", "home_office_id", "employee_id", "status", "auth_source", "sso_subject"}
)
LOCAL_ONLY_USERS = frozenset({"superadmin"})

USER_ROLES = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT ur.*, r.role_code, r.name_en AS role_name_en,"
            " o.office_code AS scope_office_code, o.name_en AS scope_office_name_en,"
            " (ur.valid_from <= current_date AND (ur.valid_to IS NULL OR ur.valid_to >= current_date))"
            " AS is_current"
            " FROM hr.user_roles ur JOIN hr.roles r ON r.id = ur.role_id"
            " LEFT JOIN hr.offices o ON o.id = ur.scope_office_id"
        )
    ),
    fields={
        "role": F("role_code", "text", sortable=True),
        "scope": F("scope_kind", "text"),
        "current": F("is_current", "bool"),
        "valid_from": F("valid_from", "date", sortable=True),
    },
    text_columns=("role_code", "role_name_en"),
    default_sort="-valid_from",
)

_GET_USER: LiteralString = "SELECT * FROM hr.v_users_with_roles WHERE id = %s"
_SIGN_IN: LiteralString = "SELECT auth_source, sso_subject FROM hr.app_users WHERE id = %s"
_HOME_OFFICE: LiteralString = "SELECT home_office_id FROM hr.app_users WHERE id = %s"
_MIN_LENGTH: LiteralString = "SELECT hr.param('password_min_length')::int"
_INSERT_USER: LiteralString = (
    "INSERT INTO hr.app_users"
    " (username, display_name, email, home_office_id, employee_id, password_hash, must_change_password)"
    " VALUES (%s, %s, %s, %s, %s, %s, true) RETURNING id"
)
_END_SESSIONS: LiteralString = "SELECT hr.end_user_sessions(%s, 'forced')"
_INSERT_USER_ROLE: LiteralString = (
    "INSERT INTO hr.user_roles (user_id, role_id, scope_kind, scope_office_id, valid_from, valid_to)"
    " VALUES (%s, %s, %s, %s, coalesce(%s, current_date), %s) RETURNING *"
)


async def get_user(conn: AsyncConnection[Any], user_id: Any) -> dict[str, Any]:
    user = await one_or_404(conn, _GET_USER, (user_id,), "user")
    # Single sign-on (spec 42 E): how the user signs in.
    sign_in = await fetch_one(conn, _SIGN_IN, (user_id,))
    user.update(sign_in or {"auth_source": "local", "sso_subject": None})
    return user


async def home_office(conn: AsyncConnection[Any], user_id: Any) -> Any:
    return await fetch_val(conn, _HOME_OFFICE, (user_id,))


def user_filter(user_id: Any) -> tuple[sql.Composable, list[Any]]:
    return sql.SQL("user_id = %s"), [user_id]


@handler("users.create", UserCreate)
async def create_user(conn: AsyncConnection[Any], args: UserCreate) -> dict[str, Any]:
    """The temporary password is returned once, to whoever applies the change (the
    checker when the change was approved), and is never stored in plain form."""
    min_length = int(await fetch_val(conn, _MIN_LENGTH))
    temporary = generate_temporary(args.username, min_length)
    temp_hash = await run_in_threadpool(hash_password, temporary)
    user_id = await fetch_val(
        conn,
        _INSERT_USER,
        (args.username, args.display_name, args.email, args.home_office_id, args.employee_id, temp_hash),
    )
    return {"user": await get_user(conn, user_id), "temporary_password": temporary}


@handler("users.update", UpdateArgs)
async def update_user(conn: AsyncConnection[Any], args: UpdateArgs) -> dict[str, Any]:
    if args.changes.get("auth_source", "local") != "local":
        username = await fetch_val(conn, "SELECT username FROM hr.app_users WHERE id = %s", (args.id,))
        if username in LOCAL_ONLY_USERS:
            raise AppError(422, "local_sign_in_only", "The superadmin account always signs in locally.")
    await apply_update(conn, ("hr", "app_users"), args.id, args.version, args.changes, USER_EDITABLE)
    if args.changes.get("status") == "disabled":
        await conn.execute(_END_SESSIONS, (args.id,))
    return await get_user(conn, args.id)  # never the app_users row: it holds the hash


@handler("users.assign_role", RoleAssignArgs)
async def assign_role(conn: AsyncConnection[Any], args: RoleAssignArgs) -> dict[str, Any]:
    row = await fetch_one(
        conn,
        _INSERT_USER_ROLE,
        (args.user_id, args.role_id, args.scope_kind, args.scope_office_id, args.valid_from, args.valid_to),
    )
    assert row is not None  # noqa: S101
    return with_version(row)


@handler("users.end_role", EndRoleArgs)
async def end_role(conn: AsyncConnection[Any], args: EndRoleArgs) -> dict[str, Any]:
    return await apply_update(
        conn, ("hr", "user_roles"), args.id, args.version, {"valid_to": args.valid_to}, {"valid_to"}
    )
