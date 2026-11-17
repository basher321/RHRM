"""b26: create and deactivate a designation; changing its code is refused; a
branch_manager cannot create one (403)."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices, make_role, user_headers

URL = "/api/v1/admin/masters/designations"


async def test_masters(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B26")
    await make_role(auth_env, "b26_masters", {"masters": ("view", "create", "edit")})
    headers = await user_headers(
        auth_env, "b26_editor", "B26-Editor-Pass-2026", (("b26_masters", "all_offices", None),)
    )
    client = auth_env.client
    await as_user(auth_env.conn, auth_env.superadmin_id)
    rank = await fetch_val(auth_env.conn, "SELECT max(rank_order) + 1 FROM hr.designations")
    body = {
        "desig_code": "b26_test",
        "short_name": "B26",
        "name_en": "B26 Test Designation",
        "staff_category": "officer",
        "rank_order": rank,
    }

    created = await client.post(URL, json=body, headers=headers)
    assert created.status_code == 201, created.text
    item = created.json()
    assert item["desig_code"] == "b26_test" and item["is_active"] is True

    code_change = await client.patch(
        f"{URL}/{item['id']}", json={"version": item["version"], "desig_code": "b26_other"}, headers=headers
    )
    assert code_change.status_code == 422
    assert code_change.json()["error"]["code"] == "code_immutable"

    unknown_field = await client.patch(
        f"{URL}/{item['id']}", json={"version": item["version"], "colour": "red"}, headers=headers
    )
    assert unknown_field.status_code == 422

    wrong_type = await client.post(
        URL, json={**body, "desig_code": "b26_x", "rank_order": "high"}, headers=headers
    )
    assert wrong_type.status_code == 422

    deactivated = await client.post(
        f"{URL}/{item['id']}/deactivate", json={"version": item["version"]}, headers=headers
    )
    assert deactivated.status_code == 200, deactivated.text
    assert deactivated.json()["is_active"] is False
    still_readable = await client.get(f"{URL}/{item['id']}", headers=headers)
    assert still_readable.status_code == 200 and still_readable.json()["is_active"] is False

    listed = await client.get(URL, params={"f.code.eq": "b26_test", "f.active.eq": "false"}, headers=headers)
    assert listed.json()["total"] == 1

    manager = await user_headers(
        auth_env,
        "b26_manager",
        "B26-Manager-Pass-2026",
        (("branch_manager", "own_office", offices["branch_a"]),),
        home_office_id=offices["branch_a"],
    )
    denied = await client.post(URL, json={**body, "desig_code": "b26_denied"}, headers=manager)
    assert denied.status_code == 403
    assert denied.json()["error"]["detail"] == {"resource": "masters", "action": "create"}

    assert (await client.get("/api/v1/admin/masters/planets", headers=headers)).status_code == 404
