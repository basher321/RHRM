"""Single sign-on hook (spec 42 E). Off unless RAKUB_SSO_MODE says otherwise.

iis_windows: IIS (Windows Authentication) in front of the app forwards the signed-in
  Windows user in X-Remote-User ('DOMAIN\\user') together with X-SSO-Proxy-Secret. The
  header is trusted only when the secret equals RAKUB_SSO_PROXY_SECRET (constant-time
  compare); otherwise it is ignored. GET /api/v1/auth/sso then starts a normal session.
ldap: POST /api/v1/auth/login checks the password of a user with auth_source 'sso' or
  'both' by an LDAPS simple bind as 'DOMAIN\\user' instead of the local hash.

The superadmin account always signs in locally, whatever its row says.
"""

import hmac
from collections.abc import Callable

from fastapi import Request

from app.config import Settings

REMOTE_USER_HEADER = "x-remote-user"
PROXY_SECRET_HEADER = "x-sso-proxy-secret"  # noqa: S105 - a header name
LOCAL_ONLY_USERS = frozenset({"superadmin"})
MAX_SUBJECT = 256

LdapBind = Callable[[Settings, str, str], bool]


def normalise_subject(value: str) -> str | None:
    """'DOMAIN\\user' (or 'user@domain' from some proxies) -> lower-case 'domain\\user'."""
    subject = value.strip()
    if not subject or len(subject) > MAX_SUBJECT or any(ord(c) < 32 for c in subject):
        return None
    if "\\" not in subject and "@" in subject:
        user, _, domain = subject.partition("@")
        subject = f"{domain.split('.')[0]}\\{user}"
    return subject.lower()


def iis_subject(request: Request, settings: Settings) -> str | None:
    """The forwarded Windows user, only when the proxy secret is right."""
    if settings.sso_mode != "iis_windows" or settings.sso_proxy_secret is None:
        return None
    given = request.headers.get(PROXY_SECRET_HEADER, "")
    expected = settings.sso_proxy_secret.get_secret_value()
    if not hmac.compare_digest(given.encode("utf-8"), expected.encode("utf-8")):
        return None
    return normalise_subject(request.headers.get(REMOTE_USER_HEADER, ""))


def bind_name(settings: Settings, subject: str) -> str:
    """The bind user for a subject: 'domain\\user' as stored, or RAKUB_LDAP_DOMAIN\\user."""
    if "\\" in subject:
        return subject
    return f"{settings.ldap_domain}\\{subject}"


def ldap_bind(settings: Settings, subject: str, password: str) -> bool:
    """True when the directory accepts the password (LDAPS simple bind). An empty password
    is refused here: many directories treat it as an anonymous bind that 'succeeds'."""
    if not password or not settings.ldap_url:
        return False
    import ldap3  # loaded only in ldap mode
    from ldap3.core.exceptions import LDAPException

    server = ldap3.Server(settings.ldap_url, use_ssl=True, connect_timeout=settings.ldap_timeout_seconds)
    connection = ldap3.Connection(
        server,
        user=bind_name(settings, subject),
        password=password,
        authentication=ldap3.SIMPLE,
        receive_timeout=settings.ldap_timeout_seconds,
        raise_exceptions=False,
    )
    try:
        return bool(connection.bind())
    except LDAPException:
        return False
    finally:
        try:
            connection.unbind()
        except LDAPException:
            pass


def get_ldap_bind(request: Request) -> LdapBind:
    """The LDAP check in use (tests put a fake directory in app.state.ldap_bind)."""
    return getattr(request.app.state, "ldap_bind", None) or ldap_bind
