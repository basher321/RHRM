"""b32: a zone override added through the API is used by hr.param_for_office for a branch
in that zone and not for a branch in another zone."""

from datetime import date

from app.db import fetch_val
from tests.conftest import SUPER_ADMIN, AuthEnv, approval_rules_off, as_user, make_offices, user_headers


async def test_office_params(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B32")
    await approval_rules_off(auth_env, "system_parameters")
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "INSERT INTO hr.system_parameters (param_key, category, value_type, param_value, effective_from,"
        " description_en) VALUES ('b32_key', 'functional', 'text', 'G', '2000-01-01', 'B32 test')"
    )
    admin = await user_headers(auth_env, "b32_admin", "B32-Admin-Pass-2026", SUPER_ADMIN)
    client = auth_env.client

    added = await client.post(
        "/api/v1/admin/parameters/b32_key/values",
        json={"value": "Z", "effective_from": date.today().isoformat(), "office_id": str(offices["zone_a"])},
        headers=admin,
    )
    assert added.status_code == 201, added.text
    assert added.json()["office_id"] == str(offices["zone_a"])

    await as_user(auth_env.conn, auth_env.superadmin_id)
    query = "SELECT hr.param_for_office('b32_key', %s)"
    assert await fetch_val(auth_env.conn, query, (offices["branch_a"],)) == "Z"
    assert await fetch_val(auth_env.conn, query, (offices["branch_b"],)) == "G"
    assert await fetch_val(auth_env.conn, "SELECT hr.param('b32_key')") == "G"

    current = await client.get("/api/v1/admin/parameters", params={"f.key.eq": "b32_key"}, headers=admin)
    assert current.status_code == 200
    by_office = {item["office_id"]: item["param_value"] for item in current.json()["items"]}
    assert by_office == {None: "G", str(offices["zone_a"]): "Z"}

    history = await client.get("/api/v1/admin/parameters/b32_key/history", headers=admin)
    assert history.json()["total"] == 2

    unknown = await client.post(
        "/api/v1/admin/parameters/b32_missing/values",
        json={"value": "x", "effective_from": "2026-01-01"},
        headers=admin,
    )
    assert unknown.status_code == 404
