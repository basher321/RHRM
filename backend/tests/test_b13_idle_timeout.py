"""b13: with the session's last_seen_at moved back 16 minutes (limit 15), /me returns
401 and the session is ended 'timeout'. /auth/session reports the time left."""

from tests.conftest import SELF_SERVICE, AuthEnv, as_user, bearer, login, make_user

PASSWORD = "B13-Timeout-Pass-2026"


async def test_idle_session_times_out(auth_env: AuthEnv) -> None:
    user_id = await make_user(auth_env, "b13_user", PASSWORD, SELF_SERVICE)
    token = (await login(auth_env.client, "b13_user", PASSWORD, api=True)).json()["token"]

    info = await auth_env.client.get("/api/v1/auth/session", headers=bearer(token))
    assert info.status_code == 200, info.text
    assert 0 < info.json()["seconds_left"] <= 15 * 60

    await as_user(auth_env.conn, user_id)
    await auth_env.conn.execute(
        "UPDATE hr.user_sessions SET last_seen_at = now() - interval '16 minutes' WHERE user_id = %s",
        (user_id,),
    )

    response = await auth_env.client.get("/api/v1/auth/me", headers=bearer(token))
    assert response.status_code == 401
    assert response.json()["error"]["code"] == "not_authenticated"

    await as_user(auth_env.conn, user_id)
    cur = await auth_env.conn.execute(
        "SELECT end_reason FROM hr.user_sessions WHERE user_id = %s", (user_id,)
    )
    assert await cur.fetchall() == [("timeout",)]
