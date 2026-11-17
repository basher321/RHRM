"""b28: a hidden field rule makes hr.field_access return 'hidden' for that role's user;
is_required with access 'read' is refused (422)."""

from app.db import fetch_val
from tests.conftest import (
    SUPER_ADMIN,
    AuthEnv,
    approval_rules_off,
    as_user,
    make_role,
    make_user,
    user_headers,
)

FIELD_ACCESS = "SELECT hr.field_access('employee_records', %s)"


async def test_field_rules(auth_env: AuthEnv) -> None:
    await approval_rules_off(auth_env, "users_roles")
    admin = await user_headers(auth_env, "b28_admin", "B28-Admin-Pass-2026", SUPER_ADMIN)
    role_id = await make_role(auth_env, "b28_role", {"employee_records": ("view", "edit")})
    user_id = await make_user(
        auth_env, "b28_user", "B28-User-Pass-2026", (("b28_role", "all_offices", None),)
    )
    client = auth_env.client
    url = f"/api/v1/admin/roles/{role_id}/field-rules"

    await as_user(auth_env.conn, user_id)
    assert await fetch_val(auth_env.conn, FIELD_ACCESS, ("mobile",)) == "edit"

    hidden = await client.post(
        url,
        json={"resource_code": "employee_records", "field_name": "mobile", "access": "hidden"},
        headers=admin,
    )
    assert hidden.status_code == 201, hidden.text
    await as_user(auth_env.conn, user_id)
    assert await fetch_val(auth_env.conn, FIELD_ACCESS, ("mobile",)) == "hidden"
    assert await fetch_val(auth_env.conn, FIELD_ACCESS, ("email",)) == "edit"  # no rule: from the grid

    required_read = await client.post(
        url,
        json={
            "resource_code": "employee_records",
            "field_name": "email",
            "access": "read",
            "is_required": True,
        },
        headers=admin,
    )
    assert required_read.status_code == 422, required_read.text
    assert required_read.json()["error"]["code"] == "rule_violation"

    required_edit = await client.post(
        url,
        json={
            "resource_code": "employee_records",
            "field_name": "email",
            "access": "edit",
            "is_required": True,
        },
        headers=admin,
    )
    assert required_edit.status_code == 201, required_edit.text

    to_read = await client.patch(
        f"{url}/{hidden.json()['id']}",
        json={"version": hidden.json()["version"], "access": "read"},
        headers=admin,
    )
    assert to_read.status_code == 200, to_read.text
    await as_user(auth_env.conn, user_id)
    assert await fetch_val(auth_env.conn, FIELD_ACCESS, ("mobile",)) == "read"

    listed = await client.get(url, params={"f.required.eq": "true"}, headers=admin)
    assert listed.status_code == 200 and listed.json()["total"] == 1
