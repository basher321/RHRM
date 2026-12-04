"""b160: SSO mode iis_windows - the right proxy secret and a linked user start a session;
a wrong secret means the header is ignored (401); an unlinked subject gets 401
'sso_not_linked'. An SSO-only user is not asked to change a local password (036)."""

import uuid

from pydantic import SecretStr

from tests.conftest import AuthEnv, as_user, make_user, session_cookie

PROXY_SECRET = "test-only-proxy-secret-not-a-secret-0123456789"
URL = "/api/v1/auth/sso"


async def link(env: AuthEnv, user_id: uuid.UUID, subject: str, source: str = "sso") -> None:
    """Links a test user to a directory subject; 'sso' users have no local password."""
    await as_user(env.conn, env.superadmin_id)
    await env.conn.execute(
        "UPDATE hr.app_users SET auth_source = %s, sso_subject = %s,"
        " password_changed_at = CASE WHEN %s = 'sso' THEN NULL ELSE password_changed_at END"
        " WHERE id = %s",
        (source, subject, source, user_id),
    )


async def test_sso_iis(auth_env: AuthEnv) -> None:
    client = auth_env.client
    settings = auth_env.app.state.settings

    r = await client.get(URL)
    assert r.status_code == 404 and r.json()["error"]["code"] == "sso_off"

    settings.sso_mode = "iis_windows"
    settings.sso_proxy_secret = SecretStr(PROXY_SECRET)
    user_id = await make_user(auth_env, "b160_sso", "Unused-Local-Pass-2026")
    await link(auth_env, user_id, "rakub\\b160_sso")

    good = {"X-Remote-User": "RAKUB\\B160_SSO", "X-SSO-Proxy-Secret": PROXY_SECRET}
    r = await client.get(URL, headers=good)
    client.cookies.clear()
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["user"]["username"] == "b160_sso" and body["must_change_password"] is False
    assert body["password_expired"] is False and body["csrf_token"]
    cookie = session_cookie(r)

    r = await client.get("/api/v1/auth/me", headers={"Cookie": f"rakub_session={cookie}"})
    assert r.status_code == 200, r.text
    assert r.json()["password_expired"] is False

    wrong = {"X-Remote-User": "RAKUB\\b160_sso", "X-SSO-Proxy-Secret": "wrong-" + PROXY_SECRET}
    r = await client.get(URL, headers=wrong)
    assert r.status_code == 401 and r.json()["error"]["code"] == "not_authenticated"
    r = await client.get(URL, headers={"X-Remote-User": "RAKUB\\b160_sso"})
    assert r.status_code == 401 and r.json()["error"]["code"] == "not_authenticated"

    unlinked = {"X-Remote-User": "RAKUB\\nobody_here", "X-SSO-Proxy-Secret": PROXY_SECRET}
    r = await client.get(URL, headers=unlinked)
    assert r.status_code == 401 and r.json()["error"]["code"] == "sso_not_linked"

    # A local-only user cannot be reached through the header.
    local_id = await make_user(auth_env, "b160_local", "Local-Pass-2026-xyz")
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "UPDATE hr.app_users SET sso_subject = 'rakub\\b160_local' WHERE id = %s", (local_id,)
    )
    r = await client.get(URL, headers={**good, "X-Remote-User": "RAKUB\\b160_local"})
    assert r.status_code == 401 and r.json()["error"]["code"] == "sso_not_linked"
