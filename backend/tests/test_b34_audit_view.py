"""b34: a change made through the API appears in /audit/log with the username; a user
without audit_trail 'view' gets 403."""

from datetime import date

from tests.conftest import SELF_SERVICE, SUPER_ADMIN, AuthEnv, approval_rules_off, make_offices, user_headers


async def test_audit_view(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B34")
    await approval_rules_off(auth_env, "organisation")
    admin = await user_headers(auth_env, "b34_admin", "B34-Admin-Pass-2026", SUPER_ADMIN)
    user = await user_headers(auth_env, "b34_user", "B34-User-Pass-2026", SELF_SERVICE)
    client = auth_env.client
    zone_url = f"/api/v1/admin/offices/{offices['zone_a']}"

    zone = await client.get(zone_url, headers=admin)
    changed = await client.patch(
        zone_url, json={"version": zone.json()["version"], "phone": "0721-000034"}, headers=admin
    )
    assert changed.status_code == 200, changed.text

    today = date.today().isoformat()
    log = await client.get(
        "/api/v1/audit/log",
        params={
            "f.row_id.eq": str(offices["zone_a"]),
            "f.action.eq": "update",
            "f.occurred_at.between": f"{today},{today}",
        },
        headers=admin,
    )
    assert log.status_code == 200, log.text
    rows = log.json()["items"]
    assert any(r["username"] == "b34_admin" and "phone" in (r["changed_columns"] or []) for r in rows), rows
    assert all(r["table_name"] == "hr.offices" for r in rows)

    denied = await client.get("/api/v1/audit/log", headers=user)
    assert denied.status_code == 403
    assert denied.json()["error"]["detail"] == {"resource": "audit_trail", "action": "view"}
    assert (await client.get("/api/v1/audit/login-attempts", headers=admin)).status_code == 200
    assert (await client.get("/api/v1/audit/sensitive-reveals", headers=admin)).status_code == 200
