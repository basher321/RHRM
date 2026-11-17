"""b12: /me works with the cookie and with a Bearer token; without either it is 401."""

import time

from app.security.sessions import token_hash
from tests.conftest import SELF_SERVICE, AuthEnv, bearer, cookie_auth, login, make_user

PASSWORD = "B12-Session-Pass-2026"


async def test_me_with_cookie_bearer_and_nothing(auth_env: AuthEnv) -> None:
    user_id = await make_user(auth_env, "b12_user", PASSWORD, SELF_SERVICE)
    client = auth_env.client

    by_cookie = await login(client, "b12_user", PASSWORD)
    me = await client.get("/api/v1/auth/me", headers=cookie_auth(by_cookie, with_csrf=False))
    assert me.status_code == 200, me.text
    assert me.json()["user"]["id"] == str(user_id)

    by_api = await login(client, "b12_user", PASSWORD, api=True)
    me = await client.get("/api/v1/auth/me", headers=bearer(by_api.json()["token"]))
    assert me.status_code == 200, me.text
    assert me.json()["user"]["username"] == "b12_user"

    for headers in ({}, bearer("x" * 43), {"Cookie": "rakub_session=" + "y" * 43}, bearer("short")):
        response = await client.get("/api/v1/auth/me", headers=headers)
        assert response.status_code == 401, headers
        assert response.json()["error"]["code"] == "not_authenticated"


async def test_session_resolution_is_fast(auth_env: AuthEnv) -> None:
    """Resolving a session (what every signed-in request adds) takes under 10 ms."""
    await make_user(auth_env, "b12_fast", PASSWORD, SELF_SERVICE)
    hashed = token_hash((await login(auth_env.client, "b12_fast", PASSWORD, api=True)).json()["token"])

    runs = 50
    started = time.perf_counter()
    for _ in range(runs):
        cur = await auth_env.conn.execute("SELECT session_id FROM hr.resolve_session(%s)", (hashed,))
        assert await cur.fetchone() is not None
    average_ms = (time.perf_counter() - started) * 1000 / runs
    assert average_ms < 10, f"session resolution took {average_ms:.2f} ms on average"
