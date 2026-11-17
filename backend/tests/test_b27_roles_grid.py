"""b27: PUT permissions replaces the role's grid for the resources sent, and step 31's
require() follows it at once; a non-super_admin cannot grant a flag they do not hold."""

from tests.conftest import SUPER_ADMIN, AuthEnv, approval_rules_off, make_role, user_headers

ROLES = "/api/v1/admin/roles"
PROBE = "/api/v1/admin/masters/designations"  # guarded by require('masters', 'view')


async def test_roles_grid(auth_env: AuthEnv) -> None:
    await approval_rules_off(auth_env, "users_roles")
    admin = await user_headers(auth_env, "b27_admin", "B27-Admin-Pass-2026", SUPER_ADMIN)
    client = auth_env.client

    role = await client.post(ROLES, json={"role_code": "b27_role", "name_en": "B27 Role"}, headers=admin)
    assert role.status_code == 201, role.text
    role_id = role.json()["id"]
    target = await user_headers(
        auth_env, "b27_target", "B27-Target-Pass-2026", (("b27_role", "all_offices", None),)
    )

    assert (await client.get(PROBE, headers=target)).status_code == 403

    grid = await client.put(
        f"{ROLES}/{role_id}/permissions",
        json={"items": [{"resource_code": "masters", "can_view": True}]},
        headers=admin,
    )
    assert grid.status_code == 200, grid.text
    rows = {r["resource_code"]: r for r in grid.json()["items"]}
    assert rows["masters"]["can_view"] is True and rows["masters"]["can_edit"] is False
    assert rows["leave"]["can_view"] is False  # every resource is listed, false where no row
    assert (await client.get(PROBE, headers=target)).status_code == 200

    again = await client.put(
        f"{ROLES}/{role_id}/permissions",
        json={"items": [{"resource_code": "masters", "can_view": False}]},
        headers=admin,
    )
    assert again.status_code == 200, again.text
    assert (await client.get(PROBE, headers=target)).status_code == 403

    # create without view is refused by the database CHECK.
    no_view = await client.put(
        f"{ROLES}/{role_id}/permissions",
        json={"items": [{"resource_code": "masters", "can_create": True}]},
        headers=admin,
    )
    assert no_view.status_code == 422

    # A user admin who only views masters cannot grant masters 'edit'.
    await make_role(auth_env, "b27_user_admin", {"users_roles": ("view", "edit"), "masters": ("view",)})
    limited = await user_headers(
        auth_env, "b27_limited", "B27-Limited-Pass-2026", (("b27_user_admin", "all_offices", None),)
    )
    wider = await client.put(
        f"{ROLES}/{role_id}/permissions",
        json={"items": [{"resource_code": "masters", "can_view": True, "can_edit": True}]},
        headers=limited,
    )
    assert wider.status_code == 403
    assert wider.json()["error"]["code"] == "grant_wider_than_own"
    same = await client.put(
        f"{ROLES}/{role_id}/permissions",
        json={"items": [{"resource_code": "masters", "can_view": True}]},
        headers=limited,
    )
    assert same.status_code == 200, same.text
