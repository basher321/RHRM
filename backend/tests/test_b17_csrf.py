"""b17: a cookie-authenticated POST without X-CSRF-Token (or with a wrong one) gets 403
csrf_failed; with the right token it passes; a Bearer-authenticated POST needs none."""

from fastapi import FastAPI

from app.security.deps import CurrentUserDep
from tests.conftest import SELF_SERVICE, AuthEnv, bearer, cookie_auth, login, make_user

PASSWORD = "B17-Csrf-Pass-2026"
ROUTE = "/api/v1/_test/csrf"


def _add_write_route(app: FastAPI) -> None:
    async def write(auth: CurrentUserDep) -> dict[str, str]:
        return {"user_id": str(auth.user_id)}

    app.add_api_route(ROUTE, write, methods=["POST", "PUT", "PATCH", "DELETE"])


async def test_csrf_check(auth_env: AuthEnv) -> None:
    _add_write_route(auth_env.app)
    await make_user(auth_env, "b17_user", PASSWORD, SELF_SERVICE)
    client = auth_env.client

    signed_in = await login(client, "b17_user", PASSWORD)
    assert signed_in.status_code == 200, signed_in.text

    for method in ("POST", "PUT", "PATCH", "DELETE"):
        missing = await client.request(method, ROUTE, headers=cookie_auth(signed_in, with_csrf=False))
        assert missing.status_code == 403, f"{method}: {missing.text}"
        assert missing.json()["error"]["code"] == "csrf_failed"

    wrong_headers = cookie_auth(signed_in) | {"X-CSRF-Token": "0" * 64}
    wrong = await client.post(ROUTE, headers=wrong_headers)
    assert wrong.status_code == 403
    assert wrong.json()["error"]["code"] == "csrf_failed"

    # A token from another session does not fit this cookie.
    another = await login(client, "b17_user", PASSWORD)
    crossed = cookie_auth(signed_in) | {"X-CSRF-Token": another.json()["csrf_token"]}
    assert (await client.post(ROUTE, headers=crossed)).status_code == 403

    ok = await client.post(ROUTE, headers=cookie_auth(signed_in))
    assert ok.status_code == 200, ok.text

    # Reads need no CSRF token.
    me = await client.get("/api/v1/auth/me", headers=cookie_auth(signed_in, with_csrf=False))
    assert me.status_code == 200, me.text

    # /me hands back the same token, so a new browser tab (empty sessionStorage) can write.
    assert me.json()["csrf_token"] == signed_in.json()["csrf_token"]
    from_me = cookie_auth(signed_in, with_csrf=False) | {"X-CSRF-Token": me.json()["csrf_token"]}
    assert (await client.post(ROUTE, headers=from_me)).status_code == 200

    # Bearer requests are exempt.
    token = (await login(client, "b17_user", PASSWORD, api=True)).json()["token"]
    assert (await client.post(ROUTE, headers=bearer(token))).status_code == 200
    me_bearer = await client.get("/api/v1/auth/me", headers=bearer(token))
    assert me_bearer.json()["csrf_token"] is None
