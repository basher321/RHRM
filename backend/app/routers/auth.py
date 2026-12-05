"""Sign-in, sign-out, the current user and password change: /api/v1/auth (spec 31 D).

Login failures never reveal whether a username exists: an unknown user, a disabled user
and a wrong password all get the same 401 body, and the password is always checked with
argon2 (against a dummy hash when there is no user) so the timing is the same too. A
locked account is reported (423) before the password is looked at, so a locked account
never tells whether a guessed password was right.

Failed attempts are recorded by hr.record_login in a transaction that is committed
before the error is returned, so lockout counting is never rolled back.

Single sign-on (spec 42 E, security/sso.py): in 'ldap' mode a user with auth_source 'sso'
or 'both' is checked against the directory instead of the local hash; in 'iis_windows'
mode GET /auth/sso starts a session for the Windows user forwarded by IIS. superadmin
always signs in locally.
"""

from datetime import UTC, datetime
from typing import Any, LiteralString

from fastapi import APIRouter, Request, Response
from psycopg import AsyncConnection
from starlette.concurrency import run_in_threadpool

from app.config import Settings
from app.context import CtxDep, RequestContext
from app.db import DbDep, fetch_all, fetch_one, fetch_val, set_user
from app.errors import AppError
from app.schemas.auth import (
    ChangePasswordRequest,
    LoginRequest,
    LoginResponse,
    MenuItemOut,
    MeResponse,
    MeUser,
    RoleOut,
    SessionInfo,
    UserSummary,
)
from app.security.csrf import csrf_token
from app.security.deps import SessionDep
from app.security.passwords import check_policy, hash_password, verify_password
from app.security.sessions import (
    clear_session_cookie,
    end_other_sessions,
    end_session,
    new_token,
    read_token,
    set_session_cookie,
    start_session,
)
from app.security.sso import LOCAL_ONLY_USERS, get_ldap_bind, iis_subject

router = APIRouter(prefix="/api/v1/auth", tags=["auth"])

INVALID_CREDENTIALS_MESSAGE = "Invalid username or password"
API_CLIENT_HEADER = "x-client-type"
ACTION_ORDER = ("view", "create", "edit", "approve", "export")

_LOGIN_USER: LiteralString = (
    "SELECT user_id, password_hash, status, locked_until, must_change_password, password_expired,"
    " (status = 'locked' AND (locked_until IS NULL OR locked_until > now())) AS lock_active"
    " FROM hr.get_login_user(%s)"
)
_RECORD_LOGIN: LiteralString = "SELECT hr.record_login(%s, %s, %s, %s)"
_USER_SUMMARY: LiteralString = "SELECT id, username, display_name FROM hr.app_users WHERE id = %s"
_AUTH_SOURCE: LiteralString = "SELECT auth_source, sso_subject FROM hr.get_login_auth_source(%s)"
_SSO_USER: LiteralString = "SELECT user_id, status FROM hr.get_sso_user(%s)"
_LOGIN_FLAGS: LiteralString = (
    "SELECT must_change_password, password_expired FROM hr.get_login_user(%s)"
)

_ME_USER: LiteralString = (
    "SELECT id, username, display_name, email, home_office_id"
    " FROM hr.app_users WHERE id = hr.current_user_id()"
)
# Current assignments of active roles: the same rule as hr.has_permission.
_ME_ROLES: LiteralString = """
SELECT r.role_code AS code, r.name_en AS name, ur.scope_kind, o.name_en AS scope_office_name
  FROM hr.user_roles ur
  JOIN hr.roles r ON r.id = ur.role_id AND r.is_active
  LEFT JOIN hr.offices o ON o.id = ur.scope_office_id
 WHERE ur.user_id = hr.current_user_id()
   AND ur.valid_from <= current_date
   AND (ur.valid_to IS NULL OR ur.valid_to >= current_date)
 ORDER BY r.role_code, ur.scope_kind, o.name_en
"""
_ME_PERMISSIONS: LiteralString = """
SELECT res.resource_code,
       bool_or(rp.can_view)    AS can_view,
       bool_or(rp.can_create)  AS can_create,
       bool_or(rp.can_edit)    AS can_edit,
       bool_or(rp.can_approve) AS can_approve,
       bool_or(rp.can_export)  AS can_export
  FROM hr.user_roles ur
  JOIN hr.roles r             ON r.id = ur.role_id AND r.is_active
  JOIN hr.role_permissions rp ON rp.role_id = ur.role_id
  JOIN hr.resources res       ON res.id = rp.resource_id
 WHERE ur.user_id = hr.current_user_id()
   AND ur.valid_from <= current_date
   AND (ur.valid_to IS NULL OR ur.valid_to >= current_date)
 GROUP BY res.resource_code
 ORDER BY res.resource_code
"""
_ME_MENU: LiteralString = (
    "SELECT menu_code, parent_code, label_en, label_bn, route, sort_order FROM hr.user_menu()"
)

_OWN_ROW: LiteralString = "SELECT username, password_hash FROM hr.app_users WHERE id = hr.current_user_id()"
_MIN_LENGTH: LiteralString = "SELECT hr.param('password_min_length')::int"
_RECENT_HASHES: LiteralString = "SELECT h FROM hr.recent_password_hashes(hr.current_user_id()) AS h"
_CHANGE_OWN: LiteralString = "SELECT hr.change_own_password(%s)"


def _settings(request: Request) -> Settings:
    return request.app.state.settings


def _invalid_credentials() -> AppError:
    return AppError(401, "invalid_credentials", INVALID_CREDENTIALS_MESSAGE)


def _account_locked(locked_until: datetime | None) -> AppError:
    return AppError(
        423,
        "account_locked",
        "The account is locked. Try again later or ask an administrator to unlock it.",
        {"locked_until": locked_until.isoformat() if locked_until else None},
    )


async def _record_login(
    conn: AsyncConnection[Any], username: str, success: bool, ctx: RequestContext, reason: str | None
) -> str:
    return await fetch_val(conn, _RECORD_LOGIN, (username, success, ctx.client_ip, reason))


@router.post("/login", response_model=LoginResponse, response_model_exclude_none=True)
async def login(
    body: LoginRequest, request: Request, response: Response, ctx: CtxDep, db: DbDep
) -> LoginResponse:
    settings = _settings(request)
    username = body.username.strip().lower()
    failure: AppError | None = None
    token = ""
    user: dict[str, Any] | None = None
    account: dict[str, Any] | None = None

    async with db.transaction(ctx) as conn:
        account = await fetch_one(conn, _LOGIN_USER, (username,))
        stored_hash = account["password_hash"] if account else None
        directory_subject: str | None = None
        if settings.sso_mode == "ldap" and account is not None and username not in LOCAL_ONLY_USERS:
            source = await fetch_one(conn, _AUTH_SOURCE, (username,))
            if source and source["auth_source"] in ("sso", "both") and source["sso_subject"]:
                directory_subject = source["sso_subject"]
        if directory_subject is not None:
            bind = get_ldap_bind(request)
            verified = await run_in_threadpool(bind, settings, directory_subject, body.password)
        else:
            # Always runs (dummy hash when there is none), so timing does not reveal the user.
            verified = await run_in_threadpool(verify_password, stored_hash, body.password)

        if (
            account is None
            or account["status"] == "disabled"
            or (stored_hash is None and directory_subject is None)
        ):
            reason = "unknown_user" if account is None else "disabled"
            await _record_login(conn, username, False, ctx, reason)
            failure = _invalid_credentials()
        elif account["lock_active"]:
            await _record_login(conn, username, False, ctx, "locked")
            failure = _account_locked(account["locked_until"])
        elif not verified:
            await _record_login(conn, username, False, ctx, "bad_password")
            failure = _invalid_credentials()
        else:
            status = await _record_login(conn, username, True, ctx, None)
            if status != "active":
                failure = _account_locked(account["locked_until"])
            else:
                await set_user(conn, account["user_id"])
                token = new_token()
                await start_session(
                    conn, account["user_id"], token, ctx.client_ip, request.headers.get("user-agent")
                )
                user = await fetch_one(conn, _USER_SUMMARY, (account["user_id"],))

    # The attempt is committed above; only now is the error raised.
    if failure is not None:
        raise failure
    assert user is not None and account is not None  # noqa: S101 - set on the success path

    set_session_cookie(response, settings, token)
    response.headers["Cache-Control"] = "no-store"
    is_api_client = request.headers.get(API_CLIENT_HEADER, "").strip().lower() == "api"
    return LoginResponse(
        user=UserSummary(**user),
        must_change_password=account["must_change_password"],
        password_expired=account["password_expired"],
        csrf_token=csrf_token(settings.session_secret, token),
        token=token if is_api_client else None,
    )


def _sso_not_linked() -> AppError:
    return AppError(401, "sso_not_linked", "This Windows account is not linked to an active HRMS user.")


@router.get("/sso", response_model=LoginResponse, response_model_exclude_none=True)
async def sso(request: Request, response: Response, ctx: CtxDep, db: DbDep) -> LoginResponse:
    """Windows sign-in through IIS (RAKUB_SSO_MODE=iis_windows). The forwarded user is
    trusted only with the right X-SSO-Proxy-Secret; a linked, active user with auth_source
    'sso' or 'both' gets a normal session (same cookie, CSRF and timeouts as /login)."""
    settings = _settings(request)
    if settings.sso_mode != "iis_windows":
        raise AppError(404, "sso_off", "Windows sign-in is not enabled on this server.")
    subject = iis_subject(request, settings)
    if subject is None:
        raise AppError(401, "not_authenticated", "Sign in to continue.")

    token = ""
    user: dict[str, Any] | None = None
    flags: dict[str, Any] | None = None
    async with db.transaction(ctx) as conn:
        found = await fetch_one(conn, _SSO_USER, (subject,))
        if found is not None and found["status"] == "active":
            await set_user(conn, found["user_id"])
            user = await fetch_one(conn, _USER_SUMMARY, (found["user_id"],))
        if user is not None and user["username"] not in LOCAL_ONLY_USERS:
            status = await _record_login(conn, user["username"], True, ctx, "sso")
            if status == "active":
                flags = await fetch_one(conn, _LOGIN_FLAGS, (user["username"],))
                token = new_token()
                await start_session(
                    conn, found["user_id"], token, ctx.client_ip, request.headers.get("user-agent")
                )
    if user is None or flags is None:
        raise _sso_not_linked()

    set_session_cookie(response, settings, token)
    response.headers["Cache-Control"] = "no-store"
    is_api_client = request.headers.get(API_CLIENT_HEADER, "").strip().lower() == "api"
    return LoginResponse(
        user=UserSummary(**user),
        must_change_password=flags["must_change_password"],
        password_expired=flags["password_expired"],
        csrf_token=csrf_token(settings.session_secret, token),
        token=token if is_api_client else None,
    )


@router.post("/logout", status_code=204)
async def logout(request: Request, auth: SessionDep) -> Response:
    await end_session(auth.conn, auth.token_hash, "logout")
    response = Response(status_code=204)
    clear_session_cookie(response, _settings(request))
    return response


@router.get("/me", response_model=MeResponse)
async def me(auth: SessionDep, request: Request, response: Response) -> MeResponse:
    conn = auth.conn
    user = await fetch_one(conn, _ME_USER)
    if user is None:  # the user's own row is always visible; this is a safety net
        raise AppError(401, "not_authenticated", "Sign in to continue.")
    roles = await fetch_all(conn, _ME_ROLES)
    permissions: dict[str, list[str]] = {}
    for row in await fetch_all(conn, _ME_PERMISSIONS):
        actions = [action for action in ACTION_ORDER if row[f"can_{action}"]]
        if actions:
            permissions[row["resource_code"]] = actions
    menu = await fetch_all(conn, _ME_MENU)
    return MeResponse(
        user=MeUser(**user),
        roles=[RoleOut(**row) for row in roles],
        permissions=permissions,
        menu=[MenuItemOut(**row) for row in menu],
        must_change_password=auth.must_change_password,
        password_expired=auth.password_expired,
        idle_expires_at=auth.idle_expires_at,
        absolute_expires_at=auth.absolute_expires_at,
        csrf_token=_csrf_for(request, response),
    )


def _csrf_for(request: Request, response: Response) -> str | None:
    """CSRF token for a cookie session, so a new or restored browser tab (whose
    sessionStorage is empty) can still save. None for Bearer clients (exempt)."""
    settings = _settings(request)
    found = read_token(request, settings.cookie_name)
    if found is None or found[1] != "cookie":
        return None
    response.headers["Cache-Control"] = "no-store"
    return csrf_token(settings.session_secret, found[0])


@router.get("/session", response_model=SessionInfo)
async def session(auth: SessionDep) -> SessionInfo:
    """Calling this refreshes the session (hr.resolve_session moves last_seen_at)."""
    ends_at = min(auth.idle_expires_at, auth.absolute_expires_at)
    seconds_left = max(0, int((ends_at - datetime.now(UTC)).total_seconds()))
    return SessionInfo(
        idle_expires_at=auth.idle_expires_at,
        absolute_expires_at=auth.absolute_expires_at,
        seconds_left=seconds_left,
    )


def _reused(history: list[str], plain: str) -> bool:
    return any(verify_password(old_hash, plain) for old_hash in history)


@router.post("/change-password", status_code=204)
async def change_password(body: ChangePasswordRequest, auth: SessionDep) -> Response:
    conn = auth.conn
    own = await fetch_one(conn, _OWN_ROW)
    if own is None:
        raise AppError(401, "not_authenticated", "Sign in to continue.")

    if not await run_in_threadpool(verify_password, own["password_hash"], body.current_password):
        raise AppError(
            422,
            "password_policy",
            "The current password is not correct.",
            {"problems": ["current_password_incorrect"]},
        )

    min_length = int(await fetch_val(conn, _MIN_LENGTH))
    problems = check_policy(body.new_password, own["username"], min_length)
    if body.new_password == body.current_password:
        problems.append("same_as_current")
    else:
        history = [row["h"] for row in await fetch_all(conn, _RECENT_HASHES)]
        if await run_in_threadpool(_reused, history, body.new_password):
            problems.append("recently_used")
    if problems:
        raise AppError(
            422,
            "password_policy",
            "The new password does not meet the password rules.",
            {"problems": problems, "min_length": min_length},
        )

    new_hash = await run_in_threadpool(hash_password, body.new_password)
    await conn.execute(_CHANGE_OWN, (new_hash,))
    await end_other_sessions(conn, auth.session_id, "forced")
    return Response(status_code=204)
