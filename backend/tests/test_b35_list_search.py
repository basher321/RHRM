"""b35: employee search - keyword with a Bengali name, wildcard on employee_no, the
office_tree filter and joining_date between return the right rows; a 25-row page with
5,000 employees behind it in under 300 ms.

This module also holds the employee helpers used by b36-b48 (make_employee,
hr_headers)."""

import time
import uuid
from datetime import date

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices, make_role, user_headers

URL = "/api/v1/employees"
PASSWORD = "Employee-Test-Pass-2026"


async def hr_headers(
    env: AuthEnv,
    username: str,
    grants: dict[str, tuple[str, ...]],
    scope: tuple[str, uuid.UUID | None] = ("all_offices", None),
    home_office_id: uuid.UUID | None = None,
) -> dict[str, str]:
    """A user with a new role holding `grants`, signed in; returns the auth headers."""
    role = f"{username}_role"
    await make_role(env, role, grants)
    return await user_headers(env, username, PASSWORD, ((role, scope[0], scope[1]),), home_office_id)


async def make_employee(
    env: AuthEnv,
    employee_no: str,
    office_id: uuid.UUID,
    name_en: str,
    *,
    name_bn: str | None = None,
    joining_date: date = date(2015, 1, 1),
    date_of_birth: date = date(1985, 1, 1),
    gender: str = "male",
    post_code: str = "second_officer",
) -> uuid.UUID:
    """An employee (as superadmin) with a name from birth, permanent and mailing addresses
    from joining, and a posting at office_id from joining (sets the current office)."""
    conn = env.conn
    await as_user(conn, env.superadmin_id)
    district = await fetch_val(conn, "SELECT geo_district_id FROM hr.offices WHERE id = %s", (office_id,))
    employee_id = await fetch_val(
        conn,
        "INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,"
        " joining_date, appointed_office_id) VALUES (%s, '0001', %s, 'ssc', %s, %s, %s) RETURNING id",
        (employee_no, date_of_birth, gender, joining_date, office_id),
    )
    await conn.execute(
        "INSERT INTO hr.employee_names (employee_id, name_en, name_bn, father_name_en, mother_name_en,"
        " effective_from) VALUES (%s, %s, %s, 'Test Father', 'Test Mother', %s)",
        (employee_id, name_en, name_bn, date_of_birth),
    )
    for kind in ("permanent", "mailing"):
        await conn.execute(
            "INSERT INTO hr.employee_addresses (employee_id, address_kind, line_en, geo_district_id,"
            " effective_from) VALUES (%s, %s, %s, %s, %s)",
            (employee_id, kind, f"{employee_no} {kind} road", district, joining_date),
        )
    await conn.execute(
        "INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source,"
        " effective_from)"
        " SELECT %s, %s, d.id, p.id, 'appointment', %s FROM hr.designations d, hr.posts p"
        " WHERE d.desig_code = 'officer' AND p.post_code = %s",
        (employee_id, office_id, joining_date, post_code),
    )
    return employee_id


async def test_list_search(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B35")
    a, b, zone_a = offices["branch_a"], offices["branch_b"], offices["zone_a"]
    await make_employee(
        auth_env, "B35-001", a, "Rahim Uddin", name_bn="রহিম উদ্দিন", joining_date=date(2012, 3, 1)
    )
    await make_employee(auth_env, "B35-002", a, "Karim Ali", joining_date=date(2016, 5, 1))
    await make_employee(auth_env, "B35-003", a, "Salma Begum", gender="female", joining_date=date(2019, 7, 1))
    await make_employee(auth_env, "B35-004", b, "Jamal Hossain", joining_date=date(2016, 9, 1))
    await make_employee(
        auth_env, "B35-005", b, "Nasima Akter", gender="female", joining_date=date(2021, 1, 1)
    )
    await make_employee(
        auth_env, "B35-006", zone_a, "Rafiq Islam", joining_date=date(2017, 2, 1), post_code="field_officer"
    )
    headers = await hr_headers(auth_env, "b35_hr", {"employee_records": ("view",)})
    client = auth_env.client

    async def numbers(params: dict[str, str]) -> list[str]:
        response = await client.get(
            URL, params={**params, "sort": "employee_no", "page_size": "50"}, headers=headers
        )
        assert response.status_code == 200, response.text
        # only this test's employees: real data in the database may match the same words
        return [
            item["employee_no"] for item in response.json()["items"] if item["employee_no"].startswith("B35-")
        ]

    assert await numbers({"q": "রহিম"}) == ["B35-001"]
    assert await numbers({"q": "B35-00?"}) == [f"B35-00{n}" for n in range(1, 7)]
    in_zone_a = await numbers({"q": "B35-*", "f.office_tree.eq": str(zone_a)})
    assert in_zone_a == ["B35-001", "B35-002", "B35-003", "B35-006"]
    assert await numbers({"q": "B35-*", "f.joining_date.between": "2016-01-01,2017-12-31"}) == [
        "B35-002",
        "B35-004",
        "B35-006",
    ]
    assert await numbers({"q": "B35-*", "f.gender.eq": "female"}) == ["B35-003", "B35-005"]
    assert await numbers({"q": "B35-*", "f.office.eq": str(b)}) == ["B35-004", "B35-005"]

    bad = await client.get(URL, params={"f.office_tree.eq": "not-an-id"}, headers=headers)
    assert bad.status_code == 422 and bad.json()["error"]["code"] == "invalid_filter"


async def test_list_speed(auth_env: AuthEnv) -> None:
    """Non-functional rule: GET /employees page of 25 over 5,000 employees in < 300 ms."""
    offices = await make_offices(auth_env, "B35P")
    conn = auth_env.conn
    await as_user(conn, auth_env.superadmin_id)
    await conn.execute(
        "INSERT INTO hr.employees (employee_no, file_post_code, date_of_birth, dob_source, gender,"
        " joining_date, appointed_office_id)"
        " SELECT 'B35P-' || lpad(g::text, 5, '0'), '0001', date '1980-01-01' + (g %% 3000),"
        " 'ssc', 'male', date '2010-01-01' + (g %% 3000), %s FROM generate_series(1, 5000) AS g",
        (offices["branch_a"],),
    )
    await conn.execute(
        "INSERT INTO hr.employee_names (employee_id, name_en, father_name_en, mother_name_en, effective_from)"
        " SELECT id, 'B35P Person ' || employee_no, 'F', 'M', date_of_birth FROM hr.employees"
        " WHERE employee_no LIKE 'B35P-%'"
    )
    headers = await hr_headers(auth_env, "b35_speed", {"employee_records": ("view",)})
    params = {"q": "B35P-*", "page": "3", "sort": "employee_no"}
    await auth_env.client.get(URL, params=params, headers=headers)  # warm up

    started = time.perf_counter()
    response = await auth_env.client.get(URL, params=params, headers=headers)
    elapsed_ms = (time.perf_counter() - started) * 1000
    assert response.status_code == 200, response.text
    assert response.json()["total"] == 5000 and len(response.json()["items"]) == 25
    assert elapsed_ms < 300, f"employee list page took {elapsed_ms:.0f} ms"
