"""b20: /me for an employee_self_service user lists only the resources that role allows
and a menu without payroll or administration; superadmin's /me has every resource."""

from tests.conftest import SELF_SERVICE, AuthEnv, bearer, login, make_user

PASSWORD = "B20-Menu-Pass-2026"

# Seed (db/seed/004_security.sql): what employee_self_service may do.
SELF_SERVICE_PERMISSIONS = {
    "acr": ["view", "create"],
    "attendance": ["view"],
    "employee_records": ["view"],
    "leave": ["view", "create"],
    "nominees": ["view"],
    "provident_fund": ["view"],
}


async def test_me_for_self_service(auth_env: AuthEnv) -> None:
    await make_user(auth_env, "b20_self", PASSWORD, SELF_SERVICE)
    token = (await login(auth_env.client, "b20_self", PASSWORD, api=True)).json()["token"]

    response = await auth_env.client.get("/api/v1/auth/me", headers=bearer(token))
    assert response.status_code == 200, response.text
    me = response.json()

    assert me["user"]["username"] == "b20_self"
    assert [(r["code"], r["scope_kind"]) for r in me["roles"]] == [("employee_self_service", "own_record")]
    assert me["permissions"] == SELF_SERVICE_PERMISSIONS
    assert me["must_change_password"] is False
    assert me["password_expired"] is False
    assert me["idle_expires_at"] and me["absolute_expires_at"]

    menu = {item["menu_code"] for item in me["menu"]}
    assert {"employees", "attendance", "leave", "provident_fund"} <= menu
    assert not menu & {"payroll", "administration", "reports"}

    # Nothing secret is in the answer.
    assert "password" not in response.text.replace("must_change_password", "").replace(
        "password_expired", ""
    )


async def test_me_for_superadmin_lists_all_resources(auth_env: AuthEnv) -> None:
    cur = await auth_env.conn.execute("SELECT count(*) FROM hr.resources")
    (resource_count,) = await cur.fetchone()
    await make_user(auth_env, "b20_admin", PASSWORD, (("super_admin", "all_offices", None),))
    token = (await login(auth_env.client, "b20_admin", PASSWORD, api=True)).json()["token"]

    me = (await auth_env.client.get("/api/v1/auth/me", headers=bearer(token))).json()
    assert len(me["permissions"]) == resource_count
    assert all(
        actions == ["view", "create", "edit", "approve", "export"] for actions in me["permissions"].values()
    )
    assert {"payroll", "administration"} <= {item["menu_code"] for item in me["menu"]}
