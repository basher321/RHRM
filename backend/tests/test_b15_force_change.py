"""b15: a user with must_change_password gets 403 password_change_required on a protected
route, and can still call /me, /session and /change-password; after the change the
protected route works."""

from fastapi import FastAPI

from app.security.deps import CurrentUserDep
from tests.conftest import SELF_SERVICE, AuthEnv, bearer, login, make_user

PASSWORD = "B15-Temporary-2026"
NEW_PASSWORD = "B15-Chosen-Pass-2027"


def _add_protected_route(app: FastAPI) -> None:
    async def protected(auth: CurrentUserDep) -> dict[str, str]:
        return {"user_id": str(auth.user_id)}

    app.add_api_route("/api/v1/_test/protected", protected, methods=["GET", "POST"])


async def test_password_change_required(auth_env: AuthEnv) -> None:
    _add_protected_route(auth_env.app)
    await make_user(
        auth_env,
        "b15_user",
        PASSWORD,
        SELF_SERVICE,
        must_change_password=True,
    )
    signed_in = await login(auth_env.client, "b15_user", PASSWORD, api=True)
    assert signed_in.status_code == 200, signed_in.text
    assert signed_in.json()["must_change_password"] is True
    headers = bearer(signed_in.json()["token"])
    client = auth_env.client

    blocked = await client.get("/api/v1/_test/protected", headers=headers)
    assert blocked.status_code == 403
    assert blocked.json()["error"]["code"] == "password_change_required"

    me = await client.get("/api/v1/auth/me", headers=headers)
    assert me.status_code == 200, me.text
    assert me.json()["must_change_password"] is True
    assert (await client.get("/api/v1/auth/session", headers=headers)).status_code == 200

    changed = await client.post(
        "/api/v1/auth/change-password",
        json={"current_password": PASSWORD, "new_password": NEW_PASSWORD},
        headers=headers,
    )
    assert changed.status_code == 204, changed.text

    allowed = await client.get("/api/v1/_test/protected", headers=headers)
    assert allowed.status_code == 200, allowed.text
