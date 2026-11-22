"""b46: postings, status history and service book come back in date order; pay history
needs pay_fixation 'view'."""

from datetime import date

from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers, make_employee


async def test_history(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B46")
    employee = await make_employee(
        auth_env, "B46-1", offices["branch_a"], "B46 Person", joining_date=date(2010, 1, 1)
    )
    conn = auth_env.conn
    await as_user(conn, auth_env.superadmin_id)
    # A transfer to branch B from 2020: close the first posting, add the second.
    await conn.execute(
        "UPDATE hr.employee_postings SET effective_to = '2020-01-01' WHERE employee_id = %s", (employee,)
    )
    await conn.execute(
        "INSERT INTO hr.employee_postings"
        " (employee_id, office_id, designation_id, post_id, source, effective_from)"
        " SELECT %s, %s, d.id, p.id, 'transfer', '2020-01-01' FROM hr.designations d, hr.posts p"
        " WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer'",
        (employee, offices["branch_b"]),
    )
    await conn.execute(
        "INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from, effective_to)"
        " SELECT %s, id, '2010-01-01', '2022-01-01' FROM hr.employment_statuses"
        " WHERE status_code = 'employed'",
        (employee,),
    )
    await conn.execute(
        "INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from)"
        " SELECT %s, id, '2022-01-01' FROM hr.employment_statuses WHERE status_code = 'suspended'",
        (employee,),
    )
    hr = await hr_headers(auth_env, "b46_hr", {"employee_records": ("view",)})
    pay = await hr_headers(auth_env, "b46_pay", {"employee_records": ("view",), "pay_fixation": ("view",)})
    client = auth_env.client
    base = f"/api/v1/employees/{employee}"

    postings = (await client.get(f"{base}/postings", headers=hr)).json()
    assert [p["effective_from"] for p in postings] == ["2010-01-01", "2020-01-01"]
    assert [p["source"] for p in postings] == ["appointment", "transfer"]

    statuses = (await client.get(f"{base}/status-history", headers=hr)).json()
    assert [s["status_code"] for s in statuses] == ["employed", "suspended"]

    book = await client.get(f"{base}/service-book", headers=hr)
    assert book.status_code == 200, book.text
    dates = [row["event_date"] for row in book.json()]
    assert dates == sorted(dates)

    assert (await client.get(f"{base}/class-history", headers=hr)).status_code == 200

    refused = await client.get(f"{base}/pay-history", headers=hr)
    assert refused.status_code == 403
    assert refused.json()["error"]["detail"] == {"resource": "pay_fixation", "action": "view"}
    allowed = await client.get(f"{base}/pay-history", headers=pay)
    assert allowed.status_code == 200 and isinstance(allowed.json(), list)
