"""b86: a zone user sees only the zone's attendance and applications; a self-service user
sees only their own."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers
from tests.test_b73_device_push import att_admin, self_user
from tests.test_b78_process import DAY, day_with_punches
from tests.test_b81_leave_account import APPS, leave_type_id


async def test_scope(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B86")
    admin = await att_admin(auth_env, "b86_admin")
    zone_a = await day_with_punches(auth_env, admin, "B86A", offices["branch_a"], {"InA": ("09:00", "17:00")})
    zone_b = await day_with_punches(auth_env, admin, "B86B", offices["branch_b"], {"InB": ("09:00", "17:00")})
    a, b = zone_a["InA"], zone_b["InB"]
    zone_user = await hr_headers(
        auth_env,
        "b86_zone",
        {"attendance": ("view",), "leave": ("view",), "employee_records": ("view",)},
        scope=("office_tree", offices["zone_a"]),
    )
    me = await self_user(auth_env, "b86_self", a)
    client = auth_env.client

    for office in ("branch_a", "branch_b"):
        processed = await client.post(
            "/api/v1/attendance/process", json={"date": DAY, "office_id": str(offices[office])}, headers=admin
        )
        assert processed.status_code == 200, processed.text
    unpaid = await leave_type_id(auth_env, admin, "without_pay")
    application = {}
    for employee in (a, b):
        applied = await client.post(
            APPS,
            json={
                "employee_id": str(employee),
                "leave_type_id": unpaid,
                "from_date": "2026-12-07",
                "to_date": "2026-12-08",
                "reason": "Personal work",
            },
            headers=admin,
        )
        assert applied.status_code == 201, applied.text
        application[employee] = applied.json()["id"]

    # The zone user: zone A only.
    daily = await client.get("/api/v1/attendance/daily", params={"date": DAY, "q": "B86"}, headers=zone_user)
    assert daily.status_code == 200, daily.text
    assert [r["employee_id"] for r in daily.json()["items"]] == [str(a)]
    apps = await client.get(APPS, params={"q": "B86"}, headers=zone_user)
    assert apps.status_code == 200, apps.text
    assert [r["id"] for r in apps.json()["items"]] == [application[a]]
    assert (await client.get(f"/api/v1/employees/{b}/attendance", headers=zone_user)).json()["total"] == 0
    assert (await client.get(f"/api/v1/employees/{b}/leave-account", headers=zone_user)).status_code == 404
    hidden = await client.get("/api/v1/attendance/unmatched", headers=zone_user)
    assert hidden.status_code == 200 and hidden.json()["total"] == 0

    # The self-service user: own records only (their role's view is limited to their own
    # record, so even the HR lists return only their rows).
    own_days = await client.get("/api/v1/me/attendance", params={"month": "2026-11"}, headers=me)
    assert [d["employee_id"] for d in own_days.json()["items"]] == [str(a)]
    own_apps = await client.get("/api/v1/me/leave/applications", headers=me)
    assert [r["id"] for r in own_apps.json()["items"]] == [application[a]]
    assert (await client.get(f"{APPS}/{application[a]}", headers=me)).status_code == 200
    assert (await client.get(f"{APPS}/{application[b]}", headers=me)).status_code == 404
    hr_daily = await client.get("/api/v1/attendance/daily", params={"date": DAY}, headers=me)
    assert hr_daily.status_code == 200, hr_daily.text
    assert {r["employee_id"] for r in hr_daily.json()["items"]} == {str(a)}
    hr_apps = await client.get(APPS, headers=me)
    assert hr_apps.status_code == 200, hr_apps.text
    assert [r["id"] for r in hr_apps.json()["items"]] == [application[a]]
    other_days = await client.get(f"/api/v1/employees/{b}/attendance", headers=me)
    assert other_days.status_code == 200 and other_days.json()["total"] == 0
