"""b30: with the system_parameters rule, a new value returns 202 pending; the maker cannot
approve; another super_admin approves and the value exists; rejecting leaves nothing
changed."""

from datetime import date, timedelta

from app.db import fetch_val
from tests.conftest import SUPER_ADMIN, AuthEnv, approval_rule_on, as_user, user_headers

URL = "/api/v1/admin/parameters/b30_key/values"


async def _param(env: AuthEnv, as_of: date) -> str:
    await as_user(env.conn, env.superadmin_id)
    return await fetch_val(env.conn, "SELECT hr.param('b30_key', %s)", (as_of,))


async def test_approval_flow(auth_env: AuthEnv) -> None:
    await approval_rule_on(auth_env, "system_parameters", "edit", "super_admin")
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "INSERT INTO hr.system_parameters (param_key, category, value_type, param_value, effective_from,"
        " description_en) VALUES ('b30_key', 'functional', 'integer', '5', '2000-01-01', 'B30 test')"
    )
    maker = await user_headers(auth_env, "b30_maker", "B30-Maker-Pass-2026", SUPER_ADMIN)
    checker = await user_headers(auth_env, "b30_checker", "B30-Checker-Pass-2026", SUPER_ADMIN)
    client = auth_env.client
    today = date.today()

    # A value that does not fit the type is refused before any request is stored.
    bad = await client.post(URL, json={"value": "abc", "effective_from": today.isoformat()}, headers=maker)
    assert bad.status_code == 422, bad.text

    pending = await client.post(URL, json={"value": "7", "effective_from": today.isoformat()}, headers=maker)
    assert pending.status_code == 202, pending.text
    assert pending.json()["status"] == "pending"
    request_id = pending.json()["approval_request_id"]
    assert await _param(auth_env, today) == "5"  # not applied yet

    own = await client.post(f"/api/v1/approvals/{request_id}/approve", json={}, headers=maker)
    assert own.status_code == 403, own.text
    assert own.json()["error"]["code"] == "maker_cannot_decide"

    inbox = await client.get("/api/v1/approvals/inbox", headers=checker)
    assert request_id in [item["id"] for item in inbox.json()["items"]]
    maker_inbox = await client.get("/api/v1/approvals/inbox", headers=maker)
    assert request_id not in [item["id"] for item in maker_inbox.json()["items"]]

    approved = await client.post(
        f"/api/v1/approvals/{request_id}/approve", json={"note": "ok"}, headers=checker
    )
    assert approved.status_code == 200, approved.text
    assert approved.json()["status"] == "approved"
    assert await _param(auth_env, today) == "7"

    again = await client.post(f"/api/v1/approvals/{request_id}/approve", json={}, headers=checker)
    assert again.status_code == 409

    # Rejected: nothing changes.
    tomorrow = (today + timedelta(days=1)).isoformat()
    second = await client.post(URL, json={"value": "9", "effective_from": tomorrow}, headers=maker)
    assert second.status_code == 202, second.text
    second_id = second.json()["approval_request_id"]
    rejected = await client.post(
        f"/api/v1/approvals/{second_id}/reject", json={"note": "not now"}, headers=checker
    )
    assert rejected.status_code == 200, rejected.text
    assert await _param(auth_env, today + timedelta(days=1)) == "7"

    mine = await client.get("/api/v1/approvals/mine", params={"sort": "-created"}, headers=maker)
    statuses = {item["id"]: item["status"] for item in mine.json()["items"]}
    assert statuses[request_id] == "approved" and statuses[second_id] == "rejected"

    # The maker may cancel their own pending request; the checker may not.
    third = await client.post(URL, json={"value": "11", "effective_from": tomorrow}, headers=maker)
    third_id = third.json()["approval_request_id"]
    assert (await client.post(f"/api/v1/approvals/{third_id}/cancel", headers=checker)).status_code == 403
    cancelled = await client.post(f"/api/v1/approvals/{third_id}/cancel", headers=maker)
    assert cancelled.status_code == 200 and cancelled.json()["status"] == "cancelled"
