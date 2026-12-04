"""b161: SSO mode ldap with a fake directory - an sso user signs in with the AD password
(not the local one); a local user still uses the local hash; superadmin cannot be
switched away from local sign-in."""

from app.config import Settings
from tests.conftest import SUPER_ADMIN, AuthEnv, login, make_user, user_headers
from tests.test_b160_sso_iis import link

AD_PASSWORD = "Directory-Pass-2026"
LOCAL_PASSWORD = "Local-Pass-2026-abc"


async def test_sso_ldap(auth_env: AuthEnv) -> None:
    client = auth_env.client
    settings = auth_env.app.state.settings
    settings.sso_mode = "ldap"
    settings.ldap_url = "ldaps://dc.test.invalid:636"
    settings.ldap_domain = "RAKUB"
    binds: list[str] = []

    def fake_directory(s: Settings, subject: str, password: str) -> bool:
        binds.append(subject)
        return subject == "rakub\\b161_sso" and password == AD_PASSWORD

    auth_env.app.state.ldap_bind = fake_directory

    sso_id = await make_user(auth_env, "b161_sso", LOCAL_PASSWORD)
    await link(auth_env, sso_id, "rakub\\b161_sso")
    await make_user(auth_env, "b161_local", LOCAL_PASSWORD)

    r = await login(client, "b161_sso", AD_PASSWORD)
    assert r.status_code == 200, r.text
    assert r.json()["password_expired"] is False and r.json()["must_change_password"] is False
    r = await login(client, "b161_sso", LOCAL_PASSWORD)
    assert r.status_code == 401
    assert binds == ["rakub\\b161_sso", "rakub\\b161_sso"]

    r = await login(client, "b161_local", LOCAL_PASSWORD)
    assert r.status_code == 200, r.text
    r = await login(client, "b161_local", AD_PASSWORD)
    assert r.status_code == 401
    assert len(binds) == 2  # the directory is never asked about local users

    admin = await user_headers(auth_env, "b161_admin", LOCAL_PASSWORD, SUPER_ADMIN)
    r = await client.get(f"/api/v1/admin/users/{auth_env.superadmin_id}", headers=admin)
    assert r.status_code == 200, r.text
    patch = {"version": r.json()["version"], "auth_source": "sso", "sso_subject": "RAKUB\\admin"}
    r = await client.patch(f"/api/v1/admin/users/{auth_env.superadmin_id}", json=patch, headers=admin)
    assert r.status_code == 422 and r.json()["error"]["code"] == "local_sign_in_only", r.text

    r = await client.get(f"/api/v1/admin/users/{sso_id}", headers=admin)
    patch = {"version": r.json()["version"], "auth_source": "both", "sso_subject": "RAKUB\\B161_Other"}
    r = await client.patch(f"/api/v1/admin/users/{sso_id}", json=patch, headers=admin)
    assert r.status_code in (200, 202), r.text
