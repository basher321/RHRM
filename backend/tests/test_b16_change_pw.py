"""b16: change-password refuses a new password that is too short, has no digit, contains
the username, equals the current one or is one of the last 5 (password_history_count);
an older one (6th back) and any other good one is accepted, and the user's other
sessions end while the current one stays open."""

from typing import Any

import httpx

from app.security.passwords import hash_password
from tests.conftest import SELF_SERVICE, AuthEnv, as_user, bearer, login, make_user

PASSWORD = "B16-Current-Pass-2026"
# Newest first: the first five are 'recent' (password_history_count = 5), the sixth is not.
HISTORY = [f"B16-Old-Pass-{n}-2025" for n in range(1, 7)]


async def _change(client: httpx.AsyncClient, token: str, new_password: str) -> httpx.Response:
    return await client.post(
        "/api/v1/auth/change-password",
        json={"current_password": PASSWORD, "new_password": new_password},
        headers=bearer(token),
    )


def _problems(response: httpx.Response) -> list[str]:
    assert response.status_code == 422, response.text
    error: dict[str, Any] = response.json()["error"]
    assert error["code"] == "password_policy"
    return error["detail"]["problems"]


async def test_change_password_rules(auth_env: AuthEnv) -> None:
    user_id = await make_user(auth_env, "b16_user", PASSWORD, SELF_SERVICE)

    # History rows with distinct ages (within one test transaction now() never moves).
    await as_user(auth_env.conn, auth_env.superadmin_id)
    for days_ago, old in enumerate(HISTORY, start=1):
        await auth_env.conn.execute(
            "INSERT INTO hr.user_password_history (user_id, password_hash, created_at)"
            " VALUES (%s, %s, now() - make_interval(days => %s))",
            (user_id, hash_password(old), days_ago),
        )

    client = auth_env.client
    token = (await login(client, "b16_user", PASSWORD, api=True)).json()["token"]
    other = (await login(client, "b16_user", PASSWORD, api=True)).json()["token"]

    assert "too_short" in _problems(await _change(client, token, "Ab1"))
    assert _problems(await _change(client, token, "OnlyLettersHere")) == ["no_digit"]
    assert _problems(await _change(client, token, "my-B16_USER-pass-9")) == ["contains_username"]
    assert _problems(await _change(client, token, PASSWORD)) == ["same_as_current"]
    for recent in HISTORY[:5]:
        assert _problems(await _change(client, token, recent)) == ["recently_used"], recent

    # Refusals never echo a password back.
    refused = await _change(client, token, "Ab1")
    assert "Ab1" not in refused.text and PASSWORD not in refused.text

    # A wrong current password is refused too.
    wrong = await client.post(
        "/api/v1/auth/change-password",
        json={"current_password": "Not-Current-1", "new_password": "B16-Brand-New-2027"},
        headers=bearer(token),
    )
    assert _problems(wrong) == ["current_password_incorrect"]

    # The sixth-newest is outside the history window, so it is accepted.
    changed = await _change(client, token, HISTORY[5])
    assert changed.status_code == 204, changed.text

    assert (await client.get("/api/v1/auth/me", headers=bearer(token))).status_code == 200
    ended = await client.get("/api/v1/auth/me", headers=bearer(other))
    assert ended.status_code == 401
    assert ended.json()["error"]["code"] == "not_authenticated"

    await as_user(auth_env.conn, user_id)
    cur = await auth_env.conn.execute(
        "SELECT count(*) FILTER (WHERE ended_at IS NULL),"
        "       count(*) FILTER (WHERE end_reason = 'forced')"
        "  FROM hr.user_sessions WHERE user_id = %s",
        (user_id,),
    )
    assert await cur.fetchone() == (1, 1)

    # The new password signs in; the old one no longer does.
    assert (await login(client, "b16_user", HISTORY[5])).status_code == 200
    assert (await login(client, "b16_user", PASSWORD)).status_code == 401
