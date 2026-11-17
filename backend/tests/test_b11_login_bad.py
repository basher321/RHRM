"""b11: a wrong password and an unknown username return the same 401 body; 5 failures
lock the account, and the next attempt (even with the right password) gets 423 with
locked_until."""

from datetime import datetime

import httpx

from tests.conftest import AuthEnv, login, make_user

PASSWORD = "B11-Login-Pass-2026"


def _comparable(response: httpx.Response) -> dict:
    error = dict(response.json()["error"])
    error.pop("request_id")
    return error


async def test_same_answer_for_wrong_password_and_unknown_user(auth_env: AuthEnv) -> None:
    await make_user(auth_env, "b11_user", PASSWORD)

    wrong = await login(auth_env.client, "b11_user", "Not-The-Password-1")
    unknown = await login(auth_env.client, "b11_nobody", "Not-The-Password-1")
    assert wrong.status_code == unknown.status_code == 401
    assert (
        _comparable(wrong)
        == _comparable(unknown)
        == {
            "code": "invalid_credentials",
            "message": "Invalid username or password",
            "detail": None,
        }
    )
    assert "set-cookie" not in wrong.headers


async def test_five_failures_lock_the_account(auth_env: AuthEnv) -> None:
    user_id = await make_user(auth_env, "b11_lock", PASSWORD)

    for attempt in range(5):
        response = await login(auth_env.client, "b11_lock", f"Wrong-Password-{attempt}")
        assert response.status_code == 401, f"attempt {attempt + 1}: {response.text}"

    locked = await login(auth_env.client, "b11_lock", PASSWORD)
    assert locked.status_code == 423, locked.text
    error = locked.json()["error"]
    assert error["code"] == "account_locked"
    assert datetime.fromisoformat(error["detail"]["locked_until"])
    assert "set-cookie" not in locked.headers

    # The failures were committed although each request ended in an error.
    cur = await auth_env.conn.execute(
        "SELECT count(*) FROM hr.login_attempts WHERE user_id = %s AND NOT success", (user_id,)
    )
    assert (await cur.fetchone()) == (6,)
