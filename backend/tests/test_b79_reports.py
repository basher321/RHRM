"""b79: monthly summary, late-absent, early-exit and multiple log entry return the
expected rows for test data."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b73_device_push import att_admin
from tests.test_b78_process import DAY, day_with_punches


async def test_reports(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B79")
    admin = await att_admin(auth_env, "b79_admin")
    people = await day_with_punches(
        auth_env,
        admin,
        "B79",
        offices["branch_a"],
        {
            "Fine": ("09:00", "17:00"),
            "Late": ("09:30", "17:00"),
            "Early": ("09:00", "16:30"),
            "Many": ("09:00", "12:00", "13:00", "17:00"),
            "Away": (),
        },
    )
    client = auth_env.client
    branch = str(offices["branch_a"])
    processed = await client.post(
        "/api/v1/attendance/process", json={"date": DAY, "office_id": branch}, headers=admin
    )
    assert processed.status_code == 200 and processed.json()["processed"] == 5

    late_absent = await client.get(
        "/api/v1/attendance/late-absent", params={"date": DAY, "f.office.eq": branch}, headers=admin
    )
    assert late_absent.status_code == 200, late_absent.text
    assert sorted((r["employee_name_en"], r["day_status"]) for r in late_absent.json()["items"]) == [
        ("B79 Away", "absent"),
        ("B79 Late", "late"),
    ]
    ranged = await client.get(
        "/api/v1/attendance/late-absent",
        params={"from": DAY, "to": DAY, "f.office.eq": branch},
        headers=admin,
    )
    assert ranged.json()["total"] == 2

    early = await client.get(
        "/api/v1/attendance/early-exit", params={"from": DAY, "to": DAY, "f.office.eq": branch}, headers=admin
    )
    assert early.status_code == 200, early.text
    assert [(r["employee_name_en"], r["early_exit_minutes"]) for r in early.json()["items"]] == [
        ("B79 Early", 30)
    ]
    early_one = await client.get(
        "/api/v1/attendance/early-exit",
        params={"from": DAY, "to": DAY, "employee_id": str(people["Fine"])},
        headers=admin,
    )
    assert early_one.json()["total"] == 0

    monthly = await client.get(
        "/api/v1/attendance/monthly", params={"year": 2026, "month": 11, "f.office.eq": branch}, headers=admin
    )
    assert monthly.status_code == 200, monthly.text
    rows = {r["employee_name_en"]: r for r in monthly.json()["items"]}
    assert len(rows) == 5
    assert (rows["B79 Away"]["absent"], rows["B79 Late"]["late"], rows["B79 Fine"]["present"]) == (1, 1, 1)

    summary = await client.get(
        "/api/v1/attendance/date-range-summary",
        params={"from": DAY, "to": DAY, "office_id": branch},
        headers=admin,
    )
    assert summary.status_code == 200, summary.text
    assert len(summary.json()["items"]) == 5

    log = await client.get(
        f"/api/v1/employees/{people['Many']}/punches", params={"from": DAY, "to": DAY}, headers=admin
    )
    assert log.status_code == 200, log.text
    assert [p["punched_at_local"][11:16] for p in log.json()["items"]] == ["09:00", "12:00", "13:00", "17:00"]
