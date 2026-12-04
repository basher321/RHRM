"""b49: appointment draft -> edit -> issue by a checker (the maker cannot) -> join, which
creates the employee with the first posting, 'employed' status and class; PATCH after
issue gives 409 'not_draft'; cancel keeps the reason.

This module also holds the order helpers used by b50-b52 (ids, employed, two_users)."""

import uuid
from typing import Any

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers

URL = "/api/v1/appointments"


async def ids(env: AuthEnv) -> dict[str, str]:
    """Master ids by code, as text."""
    await as_user(env.conn, env.superadmin_id)
    out: dict[str, str] = {}
    for key, query in (
        ("officer", "SELECT id FROM hr.designations WHERE desig_code = 'officer'"),
        ("so", "SELECT id FROM hr.designations WHERE desig_code = 'so'"),
        ("second_officer", "SELECT id FROM hr.posts WHERE post_code = 'second_officer'"),
        ("manager", "SELECT id FROM hr.posts WHERE post_code = 'manager'"),
        ("field_officer", "SELECT id FROM hr.posts WHERE post_code = 'field_officer'"),
        ("permanent", "SELECT id FROM hr.employee_classes WHERE class_code = 'permanent'"),
        ("district", "SELECT id FROM hr.geo_districts ORDER BY code LIMIT 1"),
    ):
        out[key] = str(await fetch_val(env.conn, query))
    return out


async def employed(env: AuthEnv, employee_id: uuid.UUID, since: str = "2015-01-01") -> None:
    """Gives a test employee (made by make_employee) the 'employed' status."""
    await as_user(env.conn, env.superadmin_id)
    await env.conn.execute(
        "INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)"
        " SELECT %s, id, %s FROM hr.employment_statuses WHERE status_code = 'employed'",
        (employee_id, since),
    )
    await env.conn.execute("SELECT hr.refresh_employee_current(current_date, %s)", (employee_id,))


async def two_users(env: AuthEnv, prefix: str, resource: str) -> tuple[dict[str, str], dict[str, str]]:
    """A maker and a checker, both with every action on `resource` and on
    employee_records."""
    grants = {resource: ("view", "create", "edit", "approve"), "employee_records": ("view", "create", "edit")}
    maker = await hr_headers(env, f"{prefix}_maker", grants)
    checker = await hr_headers(env, f"{prefix}_checker", grants)
    return maker, checker


def employee_body(no: str, district: str) -> dict[str, Any]:
    return {
        "employee_no": no,
        "file_post_code": "4901",
        "date_of_birth": "1995-03-04",
        "dob_source": "ssc",
        "gender": "male",
        "mobile": "01700004901",
        "name": {"name_en": f"{no} Person", "father_name_en": "Father", "mother_name_en": "Mother"},
        "permanent_address": {"line_en": "Village", "geo_district_id": district},
        "mailing_address": {"line_en": "House 1", "geo_district_id": district},
    }


async def test_appointment_flow(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B49")
    m = await ids(auth_env)
    maker, checker = await two_users(auth_env, "b49", "service_events")
    client = auth_env.client

    draft = {
        "order_date": "2026-01-05",
        "candidate_name_en": "B49 Candidate",
        "father_name_en": "B49 Father",
        "address_text": "Village B49",
        "office_id": str(offices["branch_a"]),
        "designation_id": m["officer"],
        "post_id": m["second_officer"],
        "class_id": m["permanent"],
        "join_by_date": "2026-02-05",
    }
    created = await client.post(URL, json=draft, headers=maker)
    assert created.status_code == 201, created.text
    appt = created.json()
    assert appt["status"] == "draft" and appt["order_no"] and appt["office_name_en"] == "B49 branch_a"

    edited = await client.patch(
        f"{URL}/{appt['id']}", json={"version": appt["version"], "comments": "checked"}, headers=maker
    )
    assert edited.status_code == 200, edited.text
    appt = edited.json()

    own = await client.post(f"{URL}/{appt['id']}/issue", json={"version": appt["version"]}, headers=maker)
    assert own.status_code == 422 and "maker" in own.json()["error"]["message"]

    issued = await client.post(
        f"{URL}/{appt['id']}/issue", json={"version": appt["version"]}, headers=checker
    )
    assert issued.status_code == 200, issued.text
    appt = issued.json()
    assert appt["status"] == "issued"

    late_edit = await client.patch(
        f"{URL}/{appt['id']}", json={"version": appt["version"], "comments": "x"}, headers=maker
    )
    assert late_edit.status_code == 409 and late_edit.json()["error"]["code"] == "not_draft"

    joined = await client.post(
        f"{URL}/{appt['id']}/join",
        json={
            "version": appt["version"],
            "joined_on": "2026-01-20",
            "employee": employee_body("B49-1", m["district"]),
        },
        headers=maker,
    )
    assert joined.status_code == 200, joined.text
    out = joined.json()
    assert out["appointment"]["status"] == "joined" and out["appointment"]["employee_no"] == "B49-1"
    emp = out["employee"]
    assert emp["joining_date"] == "2026-01-20"
    assert emp["posting"]["office_id"] == str(offices["branch_a"])
    assert emp["posting"]["designation_id"] == m["officer"]
    assert emp["status"]["code"] == "employed" and emp["class"]["code"] == "permanent"

    listed = await client.get(URL, params={"f.status.eq": "joined", "q": "B49"}, headers=maker)
    assert listed.status_code == 200 and listed.json()["total"] == 1

    other = await client.post(URL, json={**draft, "candidate_name_en": "B49 Other"}, headers=maker)
    other_row = other.json()
    not_issued = await client.post(
        f"{URL}/{other_row['id']}/join",
        json={
            "version": other_row["version"],
            "joined_on": "2026-01-20",
            "employee": employee_body("B49-2", m["district"]),
        },
        headers=maker,
    )
    assert not_issued.status_code == 409 and not_issued.json()["error"]["code"] == "not_issued"
    cancelled = await client.post(
        f"{URL}/{other_row['id']}/cancel",
        json={"version": other_row["version"], "reason": "Post filled"},
        headers=maker,
    )
    assert cancelled.status_code == 200, cancelled.text
    assert cancelled.json()["status"] == "cancelled" and cancelled.json()["cancel_reason"] == "Post filled"
