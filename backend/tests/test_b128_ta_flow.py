"""b128: an employee drafts a two-line bill via /me (DA and totals from the database) and
submits it; an HR checker checks and an approver approves (three different users);
approving more than claimed gives 422; the employee sees only their own bills."""

from typing import Any

from tests.conftest import AuthEnv
from tests.test_b35_list_search import hr_headers
from tests.test_b73_device_push import self_user
from tests.test_b111_fixation import ALL, officer, pay_env

LINES: list[dict[str, Any]] = [
    {
        "journey_date": "2026-10-05",
        "from_place": "Rajshahi",
        "to_place": "Dhaka",
        "travel_mode": "bus",
        "fare_poisha": 150000,
        "da_days_x100": 200,
        "other_poisha": 20000,
    },
    {
        "journey_date": "2026-10-07",
        "from_place": "Dhaka",
        "to_place": "Rajshahi",
        "travel_mode": "train",
        "fare_poisha": 30000,
    },
]


async def test_ta_flow(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B128")
    client = auth_env.client
    emp = await officer(auth_env, pe, "B128-1", "B128 Officer")
    other = await officer(auth_env, pe, "B128-2", "B128 Other")
    me = await self_user(auth_env, "b128_self", emp)
    approver = await hr_headers(
        auth_env, "b128_approver", {"salary_allowances": ALL, "employee_records": ("view",)}
    )

    r = await client.post(
        "/api/v1/me/ta-bills", json={"purpose": "Training at Dhaka", "lines": LINES}, headers=me
    )
    assert r.status_code == 201, r.text
    bill = r.json()
    assert bill["status"] == "draft" and len(bill["lines"]) == 2 and bill["employee_id"] == str(emp)
    first = next(x for x in bill["lines"] if x["from_place"] == "Rajshahi")
    assert first["da_rate_poisha"] > 0
    assert first["line_total_poisha"] == 150000 + 20000 + 2 * first["da_rate_poisha"]
    assert bill["amount_claimed_poisha"] == sum(x["line_total_poisha"] for x in bill["lines"])

    r = await client.post(
        f"/api/v1/me/ta-bills/{bill['id']}/submit", json={"version": bill["version"]}, headers=me
    )
    assert r.status_code == 200, r.text
    bill = r.json()
    assert bill["status"] == "submitted" and bill["allowed_actions"] == ["check", "reject", "withdraw"]

    r = await client.post(
        f"/api/v1/ta/bills/{bill['id']}/check", json={"version": bill["version"]}, headers=pe.checker
    )
    assert r.status_code == 200, r.text
    bill = r.json()
    assert bill["status"] == "checked"

    r = await client.post(
        f"/api/v1/ta/bills/{bill['id']}/approve",
        json={"version": bill["version"], "amount_approved_poisha": bill["amount_claimed_poisha"] + 1},
        headers=approver,
    )
    assert r.status_code == 422 and "exceeds" in r.json()["error"]["message"]

    r = await client.post(
        f"/api/v1/ta/bills/{bill['id']}/approve", json={"version": bill["version"]}, headers=approver
    )
    assert r.status_code == 200, r.text
    assert (
        r.json()["status"] == "approved"
        and r.json()["amount_approved_poisha"] == bill["amount_claimed_poisha"]
    )

    # The employee's own list holds only their bill.
    await client.post(
        "/api/v1/ta/bills",
        json={"employee_id": str(other), "purpose": "Other visit", "lines": LINES[1:]},
        headers=pe.maker,
    )
    r = await client.get("/api/v1/me/ta-bills", headers=me)
    assert r.status_code == 200 and [x["id"] for x in r.json()] == [bill["id"]]

    r = await client.get(
        "/api/v1/ta/travelling-bill-report", params={"f.employee.eq": str(emp)}, headers=pe.maker
    )
    assert r.status_code == 200 and r.json()["items"][0]["status"] == "approved"
