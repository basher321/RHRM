"""b39: patching a field that is 'read' for the user gives 403 field_not_editable; a
stale version gives 409 with the current version.

All requests of a test share one transaction (so now() does not move); a version one
second older than the current one stands for "someone changed it since"."""

from datetime import datetime, timedelta

from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers, make_employee


async def test_patch_fields(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B39")
    employee = await make_employee(auth_env, "B39-1", offices["branch_a"], "B39 Person")
    headers = await hr_headers(auth_env, "b39_hr", {"employee_records": ("view", "edit")})
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "INSERT INTO hr.field_rules (role_id, resource_id, field_name, access)"
        " SELECT r.id, res.id, 'mobile', 'read' FROM hr.roles r, hr.resources res"
        " WHERE r.role_code = 'b39_hr_role' AND res.resource_code = 'employee_records'"
    )
    client = auth_env.client
    url = f"/api/v1/employees/{employee}"
    version = (await client.get(url, headers=headers)).json()["version"]

    read_only = await client.patch(url, json={"version": version, "mobile": "01711111111"}, headers=headers)
    assert read_only.status_code == 403, read_only.text
    assert read_only.json()["error"]["code"] == "field_not_editable"
    assert read_only.json()["error"]["detail"]["field"] == "mobile"

    allowed = await client.patch(url, json={"version": version, "email": "b39@example.org"}, headers=headers)
    assert allowed.status_code == 200, allowed.text
    assert allowed.json()["email"] == "b39@example.org"
    current = allowed.json()["version"]

    stale = (datetime.fromisoformat(current) - timedelta(seconds=1)).isoformat()
    conflict = await client.patch(url, json={"version": stale, "email": "lost@example.org"}, headers=headers)
    assert conflict.status_code == 409, conflict.text
    assert conflict.json()["error"]["code"] == "stale_version"
    assert conflict.json()["error"]["detail"]["current_version"] == current

    # Fields outside the allow-list are refused before anything else.
    for extra in ({"employee_no": "X"}, {"current_office_id": None}):
        refused = await client.patch(url, json={"version": current, **extra}, headers=headers)
        assert refused.status_code == 422, extra
