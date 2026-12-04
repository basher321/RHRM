"""b83: cancel before start reverses; curtail on day 4 reverses the rest."""

from datetime import date, timedelta

from tests.conftest import AuthEnv, make_offices
from tests.test_b73_device_push import att_admin, staff
from tests.test_b81_leave_account import APPS, apply_and_approve, checker, leave_type_id, opening


async def test_cancel_curtail(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B83")
    admin = await att_admin(auth_env, "b83_admin")
    approver = await checker(auth_env, "b83_checker")
    employee = await staff(auth_env, "B83-1", offices["branch_a"], "B83 Traveller")
    earned = await leave_type_id(auth_env, admin, "earned_full")
    today = date.today()

    def day(offset: int) -> str:
        return (today + timedelta(days=offset)).isoformat()

    await opening(auth_env, admin, employee, earned, 5000, day(-365))
    future = await apply_and_approve(auth_env, admin, approver, employee, earned, day(10), day(12))
    started = await apply_and_approve(auth_env, admin, approver, employee, earned, day(-1), day(1))
    long = await apply_and_approve(auth_env, admin, approver, employee, earned, day(-30), day(-21))
    client = auth_env.client

    cancelled = await client.post(
        f"{APPS}/{future['id']}/cancel",
        json={"version": future["version"], "decision_note": "Plans changed"},
        headers=approver,
    )
    assert cancelled.status_code == 200, cancelled.text
    assert cancelled.json()["status"] == "cancelled"

    not_cancel = await client.post(
        f"{APPS}/{started['id']}/cancel", json={"version": started["version"]}, headers=approver
    )
    assert not_cancel.status_code == 422 and "use curtail" in not_cancel.json()["error"]["message"]

    curtailed = await client.post(
        f"{APPS}/{long['id']}/curtail",
        json={"version": long["version"], "rejoined_on": day(-27)},
        headers=approver,
    )
    assert curtailed.status_code == 200, curtailed.text
    assert curtailed.json()["status"] == "curtailed"

    ledger = (await client.get(f"/api/v1/employees/{employee}/leave-ledger", headers=admin)).json()
    reversals = {
        (r["application_id"], r["days_x100"], r["entry_date"])
        for r in ledger
        if r["entry_kind"] == "reversal"
    }
    assert {(a, d) for a, d, _ in reversals} == {(future["id"], 300), (long["id"], 700)}
    assert (long["id"], 700, day(-27)) in reversals

    # Balance once every entry is in: 50 - 3 - 3 - 10 + 3 + 7 = 44 days.
    account = await client.get(
        f"/api/v1/employees/{employee}/leave-account", params={"as_of": day(30)}, headers=admin
    )
    assert next(a for a in account.json() if a["leave_code"] == "earned_full")["balance_x100"] == 4400

    bad_day = await client.post(
        f"{APPS}/{started['id']}/curtail",
        json={"version": started["version"], "rejoined_on": day(5)},
        headers=approver,
    )
    assert bad_day.status_code == 422
