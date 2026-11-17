"""b10: a correct login returns the user and a csrf_token, sets an HttpOnly
SameSite=Strict browser-session cookie, and has no token in the body. An API client
(X-Client-Type: api) also gets the token."""

import time

from app.security.csrf import csrf_token
from app.security.sessions import token_hash
from tests.conftest import COOKIE, SELF_SERVICE, AuthEnv, as_user, login, make_user, session_cookie

PASSWORD = "B10-Login-Pass-2026"


async def test_login_ok(auth_env: AuthEnv, log_lines: list[str]) -> None:
    user_id = await make_user(auth_env, "b10_user", PASSWORD, SELF_SERVICE)

    started = time.perf_counter()
    response = await login(auth_env.client, "B10_User", PASSWORD)
    elapsed = time.perf_counter() - started
    assert response.status_code == 200, response.text
    assert elapsed < 0.5, f"login took {elapsed:.3f} s"

    body = response.json()
    assert body["user"] == {"id": str(user_id), "username": "b10_user", "display_name": "B10 User"}
    assert body["must_change_password"] is False
    assert body["password_expired"] is False
    assert "token" not in body
    assert response.headers["cache-control"] == "no-store"

    cookie_headers = [h for h in response.headers.get_list("set-cookie") if h.startswith(f"{COOKIE}=")]
    assert len(cookie_headers) == 1
    attributes = [part.strip().lower() for part in cookie_headers[0].split(";")[1:]]
    assert "httponly" in attributes
    assert "samesite=strict" in attributes
    assert "path=/" in attributes
    assert not any(a.startswith(("max-age", "expires")) for a in attributes)
    assert "secure" not in attributes  # cookie_secure is false outside production

    token = session_cookie(response)
    assert token not in response.text
    assert body["csrf_token"] == csrf_token(auth_env.app.state.settings.session_secret, token)

    # Only the token's SHA-256 is stored.
    await as_user(auth_env.conn, user_id)
    cur = await auth_env.conn.execute(
        "SELECT token_hash, end_reason FROM hr.user_sessions WHERE user_id = %s", (user_id,)
    )
    rows = await cur.fetchall()
    assert rows == [(token_hash(token), None)]

    # No log line holds the password (right or wrong), the token or its hash.
    await auth_env.client.get("/api/v1/auth/me", headers={"Authorization": f"Bearer {token}"})
    await login(auth_env.client, "b10_user", "Wrong-" + PASSWORD)
    assert len(log_lines) >= 3
    for line in log_lines:
        assert PASSWORD not in line
        assert token not in line
        assert token_hash(token) not in line


async def test_api_client_gets_the_token(auth_env: AuthEnv) -> None:
    await make_user(auth_env, "b10_api", PASSWORD, SELF_SERVICE)
    response = await login(auth_env.client, "b10_api", PASSWORD, api=True)
    assert response.status_code == 200, response.text
    assert response.json()["token"] == session_cookie(response)
