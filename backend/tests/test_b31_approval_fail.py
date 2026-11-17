"""b31: an approval whose change hits a database rule is rolled back - decision and change
together - the error is returned and the request stays pending."""

from datetime import date

from app.db import fetch_val
from tests.conftest import AuthEnv, approval_rule_on, as_user, make_offices, make_role, user_headers


async def test_approval_fail(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B31")
    await make_role(auth_env, "b31_maker_role", {"organisation": ("view", "create", "edit")})
    await make_role(auth_env, "b31_checker_role", {"organisation": ("view", "approve")})
    await approval_rule_on(auth_env, "organisation", "deactivate", "b31_checker_role")
    maker = await user_headers(
        auth_env, "b31_maker", "B31-Maker-Pass-2026", (("b31_maker_role", "all_offices", None),)
    )
    checker = await user_headers(
        auth_env, "b31_checker", "B31-Checker-Pass-2026", (("b31_checker_role", "all_offices", None),)
    )
    client = auth_env.client
    zone_url = f"/api/v1/admin/offices/{offices['zone_a']}"

    zone = await client.get(zone_url, headers=maker)
    assert zone.status_code == 200, zone.text
    # Zone A still has an active branch, so closing it will fail when it is applied.
    pending = await client.post(
        f"{zone_url}/close",
        json={"version": zone.json()["version"], "closed_on": date.today().isoformat()},
        headers=maker,
    )
    assert pending.status_code == 202, pending.text
    request_id = pending.json()["approval_request_id"]

    failed = await client.post(f"/api/v1/approvals/{request_id}/approve", json={}, headers=checker)
    assert failed.status_code == 422, failed.text
    assert failed.json()["error"]["code"] == "rule_violation"
    assert "active child" in failed.json()["error"]["message"]

    mine = await client.get("/api/v1/approvals/mine", params={"f.status.eq": "pending"}, headers=maker)
    assert request_id in [item["id"] for item in mine.json()["items"]]
    inbox = await client.get("/api/v1/approvals/inbox", headers=checker)
    assert request_id in [item["id"] for item in inbox.json()["items"]]

    await as_user(auth_env.conn, auth_env.superadmin_id)
    assert await fetch_val(
        auth_env.conn, "SELECT is_active FROM hr.offices WHERE id = %s", (offices["zone_a"],)
    )
    status = await fetch_val(
        auth_env.conn, "SELECT status FROM hr.approval_requests WHERE id = %s", (request_id,)
    )
    assert status == "pending"

    # The checker can still reject it.
    rejected = await client.post(
        f"/api/v1/approvals/{request_id}/reject", json={"note": "close branches first"}, headers=checker
    )
    assert rejected.status_code == 200, rejected.text
