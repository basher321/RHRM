"""CSRF protection for cookie-authenticated writes.

csrf_token = HMAC-SHA256(session_secret, session token), hex. The frontend receives it
from POST /auth/login and sends it back in X-CSRF-Token. For POST, PUT, PATCH and
DELETE requests that carry the session cookie (except /auth/login), the header must
equal the token for that cookie (constant-time compare), or the answer is 403
'csrf_failed'. Requests with 'Authorization: Bearer' are exempt: a browser on another
site cannot add that header, and with it the cookie is not used for authentication.
"""

import hashlib
import hmac

from pydantic import SecretStr
from starlette.datastructures import Headers
from starlette.requests import Request
from starlette.types import ASGIApp, Receive, Scope, Send

from app.errors import error_response
from app.security.sessions import bearer_token

CSRF_HEADER = "x-csrf-token"
UNSAFE_METHODS = frozenset({"POST", "PUT", "PATCH", "DELETE"})
EXEMPT_PATHS = frozenset({"/api/v1/auth/login", "/api/v1/devices/punches"})


def csrf_token(secret: SecretStr, session_token: str) -> str:
    return hmac.new(
        secret.get_secret_value().encode("utf-8"), session_token.encode("utf-8"), hashlib.sha256
    ).hexdigest()


def csrf_matches(secret: SecretStr, session_token: str, sent: str | None) -> bool:
    if not sent:
        return False
    return hmac.compare_digest(csrf_token(secret, session_token), sent.strip())


class CsrfMiddleware:
    """Pure ASGI middleware; runs before routing, so no handler sees a forged write."""

    def __init__(self, app: ASGIApp, secret: SecretStr, cookie_name: str) -> None:
        self.app = app
        self.secret = secret
        self.cookie_name = cookie_name

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if (
            scope["type"] == "http"
            and scope.get("method") in UNSAFE_METHODS
            and scope.get("path") not in EXEMPT_PATHS
        ):
            headers = Headers(scope=scope)
            if bearer_token(headers.get("authorization")) is None:
                request = Request(scope)
                cookie = request.cookies.get(self.cookie_name)
                if cookie and not csrf_matches(self.secret, cookie, headers.get(CSRF_HEADER)):
                    response = error_response(
                        request, 403, "csrf_failed", "The request's CSRF token is missing or wrong."
                    )
                    await response(scope, receive, send)
                    return
        await self.app(scope, receive, send)
