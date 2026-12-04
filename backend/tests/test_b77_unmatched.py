"""b77: an unmatched enrol ID appears in /attendance/unmatched; after registering the ID
and linking, the punches belong to the employee."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b73_device_push import PUSH, att_admin, device_with_key, punch_rows, register_id, staff


async def test_unmatched(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B77")
    admin = await att_admin(auth_env, "b77_admin")
    employee = await staff(auth_env, "B77-1", offices["branch_a"], "B77 Late Enrol")
    _, key = await device_with_key(auth_env, admin, "B77-DEV", offices["branch_a"])
    client = auth_env.client

    pushed = await client.post(
        PUSH,
        json=punch_rows("B77-ENR-1", ("2026-11-10T09:00:00+06:00", "2026-11-10T17:00:00+06:00")),
        headers={"X-Device-Key": key},
    )
    assert pushed.status_code == 200 and pushed.json()["unmatched"] == 2, pushed.text

    listed = await client.get("/api/v1/attendance/unmatched", params={"q": "B77-ENR-1"}, headers=admin)
    assert listed.status_code == 200, listed.text
    assert listed.json()["total"] == 2

    # Linking before the ID is registered changes nothing.
    early = await client.post(
        "/api/v1/attendance/unmatched/link",
        json={"device_kind": "biometric", "enrol_id": "B77-ENR-1"},
        headers=admin,
    )
    assert early.status_code == 200 and early.json()["linked"] == 0

    await register_id(auth_env, admin, employee, "biometric", "B77-ENR-1")
    linked = await client.post(
        "/api/v1/attendance/unmatched/link",
        json={"device_kind": "biometric", "enrol_id": "B77-ENR-1"},
        headers=admin,
    )
    assert linked.status_code == 200 and linked.json()["linked"] == 2, linked.text

    after = await client.get("/api/v1/attendance/unmatched", params={"q": "B77-ENR-1"}, headers=admin)
    assert after.json()["total"] == 0
    punches = await client.get(
        f"/api/v1/employees/{employee}/punches",
        params={"from": "2026-11-10", "to": "2026-11-10"},
        headers=admin,
    )
    assert punches.status_code == 200, punches.text
    assert [p["punched_at_local"][11:16] for p in punches.json()["items"]] == ["09:00", "17:00"]
