"""b84: the accrual run for an ended month credits once (a second run adds nothing); a
month that has not ended gives 422."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers
from tests.test_b73_device_push import att_admin, staff

ACCRUAL = "/api/v1/leave/accrual"


async def test_runs(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B84")
    admin = await att_admin(auth_env, "b84_admin")
    employee = await staff(auth_env, "B84-1", offices["branch_a"], "B84 On Duty")
    client = auth_env.client

    # November 2025: 30 days on duty -> earned 30 x 100 / 11 = 273 (rounded half up) and
    # half-average 250.
    first = await client.post(ACCRUAL, json={"month": "2025-11-01"}, headers=admin)
    assert first.status_code == 200, first.text
    mine = [r for r in first.json()["items"] if r["employee_id"] == str(employee)]
    assert sorted((r["leave_code"], r["duty_days"], r["credited_x100"]) for r in mine) == [
        ("earned_full", 30, 273),
        ("half_average", 30, 250),
    ]

    second = await client.post(ACCRUAL, json={"month": "2025-11-15"}, headers=admin)
    assert second.status_code == 200, second.text
    assert second.json()["month"] == "2025-11-01"
    again = [r["credited_x100"] for r in second.json()["items"] if r["employee_id"] == str(employee)]
    assert set(again) <= {0}

    ledger = await client.get(f"/api/v1/employees/{employee}/leave-ledger", headers=admin)
    assert sorted((r["leave_code"], r["entry_kind"], r["days_x100"]) for r in ledger.json()) == [
        ("earned_full", "accrual", 273),
        ("half_average", "accrual", 250),
    ]

    not_ended = await client.post(ACCRUAL, json={"month": "2099-11-01"}, headers=admin)
    assert not_ended.status_code == 422, not_ended.text
    assert "has not ended" in not_ended.json()["error"]["message"]

    # Only a user with approve on leave may start a run.
    viewer = await hr_headers(auth_env, "b84_viewer", {"leave": ("view", "edit")})
    assert (await client.post(ACCRUAL, json={"month": "2025-10-01"}, headers=viewer)).status_code == 403
