"""b80: an employee requests a correction via /me; they cannot approve; a supervisor
approves; the day becomes manual."""

from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers
from tests.test_b73_device_push import att_admin, self_user
from tests.test_b78_process import DAY, day_with_punches


async def test_corrections(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B80")
    admin = await att_admin(auth_env, "b80_admin")
    people = await day_with_punches(auth_env, admin, "B80", offices["branch_a"], {"Forgot": ("09:00",)})
    employee = people["Forgot"]
    me = await self_user(auth_env, "b80_self", employee)
    supervisor = await hr_headers(
        auth_env, "b80_supervisor", {"attendance": ("view", "edit", "approve"), "employee_records": ("view",)}
    )
    client = auth_env.client
    await client.post(
        "/api/v1/attendance/process", json={"date": DAY, "office_id": str(offices["branch_a"])}, headers=admin
    )

    days = await client.get("/api/v1/me/attendance", params={"month": "2026-11"}, headers=me)
    assert days.status_code == 200, days.text
    assert [(d["att_date"], d["out_time"]) for d in days.json()["items"]] == [(DAY, None)]

    requested = await client.post(
        "/api/v1/me/attendance/corrections",
        json={"att_date": DAY, "requested_out": "17:00", "reason": "Forgot to punch out"},
        headers=me,
    )
    assert requested.status_code == 201, requested.text
    correction = requested.json()
    assert correction["status"] == "submitted" and correction["employee_id"] == str(employee)

    mine = await client.get("/api/v1/me/attendance/corrections", headers=me)
    assert [c["id"] for c in mine.json()["items"]] == [correction["id"]]

    url = f"/api/v1/attendance/corrections/{correction['id']}"
    self_approve = await client.post(f"{url}/approve", json={"version": correction["version"]}, headers=me)
    assert self_approve.status_code == 403

    approved = await client.post(
        f"{url}/approve", json={"version": correction["version"], "decision_note": "OK"}, headers=supervisor
    )
    assert approved.status_code == 200, approved.text
    assert approved.json()["status"] == "approved"

    await as_user(auth_env.conn, auth_env.superadmin_id)
    cur = await auth_env.conn.execute(
        "SELECT is_manual, missing_out, worked_minutes, day_status,"
        " (last_out AT TIME ZONE 'Asia/Dhaka')::time::text"
        " FROM hr.attendance_days WHERE employee_id = %s AND att_date = %s",
        (employee, DAY),
    )
    assert await cur.fetchone() == (True, False, 480, "present", "17:00:00")

    # A second request can be withdrawn by the employee.
    second = await client.post(
        "/api/v1/me/attendance/corrections",
        json={"att_date": "2026-11-09", "requested_status": "present", "reason": "Was at the branch"},
        headers=me,
    )
    assert second.status_code == 201, second.text
    withdrawn = await client.post(
        f"/api/v1/me/attendance/corrections/{second.json()['id']}/withdraw",
        json={"version": second.json()["version"]},
        headers=me,
    )
    assert withdrawn.status_code == 200 and withdrawn.json()["status"] == "withdrawn", withdrawn.text
