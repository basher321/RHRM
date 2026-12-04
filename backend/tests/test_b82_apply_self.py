"""b82: an employee applies via /me (day-count first); overlap gives the database message;
another user approves; the balance falls."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b73_device_push import att_admin, self_user, staff
from tests.test_b81_leave_account import APPS, by_code, checker, leave_type_id, opening


async def test_apply_self(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B82")
    admin = await att_admin(auth_env, "b82_admin")
    approver = await checker(auth_env, "b82_checker")
    employee = await staff(auth_env, "B82-1", offices["branch_a"], "B82 Applicant")
    me = await self_user(auth_env, "b82_self", employee)
    earned = await leave_type_id(auth_env, me, "earned_full")
    await opening(auth_env, admin, employee, earned, 600, "2025-12-31")
    client = auth_env.client

    count = await client.post(
        "/api/v1/leave/day-count",
        json={
            "employee_id": str(employee),
            "leave_type_id": earned,
            "from": "2026-12-01",
            "to": "2026-12-02",
        },
        headers=me,
    )
    assert count.status_code == 200, count.text
    assert count.json() == {"days_x100": 200, "days": "2.00"}

    body = {"leave_type_id": earned, "from_date": "2026-12-01", "to_date": "2026-12-02", "reason": "Wedding"}
    applied = await client.post("/api/v1/me/leave/applications", json=body, headers=me)
    assert applied.status_code == 201, applied.text
    application = applied.json()
    assert application["status"] == "submitted" and application["days_text"] == "2.00"

    overlap = await client.post(
        "/api/v1/me/leave/applications",
        json={**body, "from_date": "2026-12-02", "to_date": "2026-12-03"},
        headers=me,
    )
    assert overlap.status_code == 422, overlap.text
    assert "leave_applications_no_overlap" in overlap.json()["error"]["message"]

    mine = await client.get("/api/v1/me/leave/applications", headers=me)
    assert [a["id"] for a in mine.json()["items"]] == [application["id"]]

    # The employee cannot approve their own application.
    own = await client.post(
        f"{APPS}/{application['id']}/approve", json={"version": application["version"]}, headers=me
    )
    assert own.status_code == 403, own.text

    waiting = await client.get("/api/v1/me/leave/approvals", headers=approver)
    assert application["id"] in [a["id"] for a in waiting.json()["items"]]
    assert (await client.get("/api/v1/me/leave/approvals", headers=me)).json()["items"] == []

    before = by_code(
        (await client.get("/api/v1/me/leave/account", params={"as_of": "2026-12-31"}, headers=me)).json(),
        "earned_full",
    )
    assert before["balance_days"] == "6.00"
    approved = await client.post(
        f"{APPS}/{application['id']}/approve", json={"version": application["version"]}, headers=approver
    )
    assert approved.status_code == 200, approved.text
    after = by_code(
        (await client.get("/api/v1/me/leave/account", params={"as_of": "2026-12-31"}, headers=me)).json(),
        "earned_full",
    )
    assert after["balance_days"] == "4.00" and after["taken_days"] == "2.00"

    # Withdrawing an approved application is not allowed; a new one can be withdrawn.
    late = await client.post(
        f"/api/v1/me/leave/applications/{application['id']}/withdraw",
        json={"version": approved.json()["version"]},
        headers=me,
    )
    assert late.status_code == 422
    second = await client.post(
        "/api/v1/me/leave/applications",
        json={**body, "from_date": "2026-12-20", "to_date": "2026-12-20"},
        headers=me,
    )
    assert second.status_code == 201, second.text
    withdrawn = await client.post(
        f"/api/v1/me/leave/applications/{second.json()['id']}/withdraw",
        json={"version": second.json()["version"]},
        headers=me,
    )
    assert withdrawn.status_code == 200 and withdrawn.json()["status"] == "withdrawn", withdrawn.text
