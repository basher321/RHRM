"""b14: logout ends the session and clears the cookie; the old cookie then gets 401."""

from tests.conftest import COOKIE, SELF_SERVICE, AuthEnv, as_user, cookie_auth, login, make_user

PASSWORD = "B14-Logout-Pass-2026"


async def test_logout(auth_env: AuthEnv) -> None:
    user_id = await make_user(auth_env, "b14_user", PASSWORD, SELF_SERVICE)
    signed_in = await login(auth_env.client, "b14_user", PASSWORD)
    headers = cookie_auth(signed_in)

    response = await auth_env.client.post("/api/v1/auth/logout", headers=headers)
    assert response.status_code == 204, response.text
    cleared = [h for h in response.headers.get_list("set-cookie") if h.startswith(f"{COOKIE}=")]
    assert cleared and ("max-age=0" in cleared[0].lower() or "expires=" in cleared[0].lower())

    await as_user(auth_env.conn, user_id)
    cur = await auth_env.conn.execute(
        "SELECT end_reason, ended_at IS NOT NULL FROM hr.user_sessions WHERE user_id = %s", (user_id,)
    )
    assert await cur.fetchall() == [("logout", True)]

    again = await auth_env.client.get("/api/v1/auth/me", headers=headers)
    assert again.status_code == 401
    assert again.json()["error"]["code"] == "not_authenticated"
