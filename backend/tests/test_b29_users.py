"""b29: creating a user returns a temporary password once; disabling a user ends their
sessions; a zone admin cannot create a user in another zone (403)."""

from tests.conftest import AuthEnv, approval_rules_off, bearer, login, make_offices, make_role, user_headers

URL = "/api/v1/admin/users"


async def test_users(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B29")
    await approval_rules_off(auth_env, "users_roles")
    await make_role(auth_env, "b29_user_admin", {"users_roles": ("view", "create", "edit")})
    zone_admin = await user_headers(
        auth_env,
        "b29_zone_admin",
        "B29-Admin-Pass-2026",
        (("b29_user_admin", "office_tree", offices["zone_a"]),),
        home_office_id=offices["zone_a"],
    )
    client = auth_env.client

    created = await client.post(
        URL,
        json={"username": "b29_new", "display_name": "B29 New", "home_office_id": str(offices["branch_a"])},
        headers=zone_admin,
    )
    assert created.status_code == 201, created.text
    assert created.headers["cache-control"] == "no-store"
    temporary = created.json()["temporary_password"]
    user = created.json()["user"]
    assert len(temporary) >= 12 and user["must_change_password"] is True
    assert "password_hash" not in user

    fetched = await client.get(f"{URL}/{user['id']}", headers=zone_admin)
    assert fetched.status_code == 200
    assert "temporary_password" not in fetched.text and temporary not in fetched.text

    listed = await client.get(URL, params={"f.username.eq": "b29_new"}, headers=zone_admin)
    assert listed.json()["total"] == 1

    signed_in = await login(client, "b29_new", temporary, api=True)
    assert signed_in.status_code == 200, signed_in.text
    assert signed_in.json()["must_change_password"] is True
    token = signed_in.json()["token"]
    assert (await client.get("/api/v1/auth/me", headers=bearer(token))).status_code == 200

    disabled = await client.patch(
        f"{URL}/{user['id']}",
        json={"version": fetched.json()["version"], "status": "disabled"},
        headers=zone_admin,
    )
    assert disabled.status_code == 200, disabled.text
    assert disabled.json()["status"] == "disabled"
    assert (await client.get("/api/v1/auth/me", headers=bearer(token))).status_code == 401
    assert (await login(client, "b29_new", temporary)).status_code == 401

    other_zone = await client.post(
        URL,
        json={
            "username": "b29_other",
            "display_name": "B29 Other",
            "home_office_id": str(offices["branch_b"]),
        },
        headers=zone_admin,
    )
    assert other_zone.status_code == 403, other_zone.text
    assert "temporary_password" not in other_zone.text
