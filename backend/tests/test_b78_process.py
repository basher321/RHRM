"""b78: processing a test Tuesday gives present / late / absent rows as in the step 13
rules; /attendance/daily shows them.

Also holds day_with_punches(), used by b79, b80 and b86."""

import uuid

from tests.conftest import AuthEnv, make_offices
from tests.test_b73_device_push import PUSH, att_admin, device_with_key, punch_rows, register_id, staff

DAY = "2026-11-10"  # a Tuesday, a working day


async def day_with_punches(
    env: AuthEnv,
    admin: dict[str, str],
    prefix: str,
    office_id: uuid.UUID,
    people: dict[str, tuple[str, ...]],
) -> dict[str, uuid.UUID]:
    """One employee per name with a biometric ID and the given local HH:MM punches on DAY
    (pushed through a device); returns {name: employee_id}."""
    _, key = await device_with_key(env, admin, f"{prefix}-DEV", office_id)
    out: dict[str, uuid.UUID] = {}
    for n, (name, times) in enumerate(people.items(), start=1):
        employee = await staff(env, f"{prefix}-{n}", office_id, f"{prefix} {name}")
        await register_id(env, admin, employee, "biometric", f"{prefix}-ENR-{n}")
        out[name] = employee
        if times:
            body = punch_rows(f"{prefix}-ENR-{n}", tuple(f"{DAY}T{t}:00+06:00" for t in times))
            pushed = await env.client.post(PUSH, json=body, headers={"X-Device-Key": key})
            assert pushed.status_code == 200, pushed.text
    return out


async def test_process(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B78")
    admin = await att_admin(auth_env, "b78_admin")
    people = await day_with_punches(
        auth_env,
        admin,
        "B78",
        offices["branch_a"],
        {"OnTime": ("09:10", "17:05"), "Late": ("09:20", "17:00"), "Absent": ()},
    )
    client = auth_env.client

    processed = await client.post(
        "/api/v1/attendance/process", json={"date": DAY, "office_id": str(offices["branch_a"])}, headers=admin
    )
    assert processed.status_code == 200, processed.text
    assert processed.json()["processed"] == 3

    daily = await client.get(
        "/api/v1/attendance/daily", params={"date": DAY, "office_tree": str(offices["zone_a"])}, headers=admin
    )
    assert daily.status_code == 200, daily.text
    by_name = {r["employee_name_en"]: r for r in daily.json()["items"]}
    assert set(by_name) == {"B78 OnTime", "B78 Late", "B78 Absent"}
    assert (by_name["B78 OnTime"]["day_status"], by_name["B78 OnTime"]["late_minutes"]) == ("present", 0)
    assert by_name["B78 OnTime"]["in_time"].startswith("09:10")
    assert (by_name["B78 Late"]["day_status"], by_name["B78 Late"]["late_minutes"]) == ("late", 20)
    assert by_name["B78 Absent"]["day_status"] == "absent"

    # Zone B's tree has none of them; a range run covers the day again without duplicates.
    other = await client.get(
        "/api/v1/attendance/daily", params={"date": DAY, "office_tree": str(offices["zone_b"])}, headers=admin
    )
    assert other.json()["total"] == 0
    ranged = await client.post(
        "/api/v1/attendance/process-range",
        json={"from": "2026-11-09", "to": DAY, "office_id": str(offices["branch_a"])},
        headers=admin,
    )
    assert ranged.status_code == 200, ranged.text
    assert set(ranged.json()["days"]) == {"2026-11-09", DAY}
    single = await client.get(
        f"/api/v1/employees/{people['Late']}/attendance", params={"from": DAY, "to": DAY}, headers=admin
    )
    assert single.json()["total"] == 1 and single.json()["items"][0]["day_status"] == "late"

    too_long = await client.post(
        "/api/v1/attendance/process-range", json={"from": "2026-10-01", "to": "2026-11-10"}, headers=admin
    )
    assert too_long.status_code == 422
