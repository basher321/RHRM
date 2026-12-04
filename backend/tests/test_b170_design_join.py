"""b170: the design's Joining & Release, Employee Register and Pay Fixation forms. An
appointment is saved without designation / post / class; joining supplies them together
with an employee without Employee ID, file post code or address districts (filled by the
backend); a promotion order and a charge handover take the employee's present post and
office; a pay fixation with only the new basic pay gets its grade and step."""

from app.db import fetch_one, fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import make_employee
from tests.test_b49_appointments import employed, ids, two_users


async def test_design_join(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B170")
    m = await ids(auth_env)
    maker, checker = await two_users(auth_env, "b170", "service_events")
    client = auth_env.client

    r = await client.post(
        "/api/v1/appointments",
        json={
            "order_date": "2026-01-05",
            "candidate_name_en": "B170 Candidate",
            "office_id": str(offices["branch_a"]),
            "join_by_date": "2026-01-20",
        },
        headers=maker,
    )
    assert r.status_code == 201, r.text
    appt = r.json()
    assert appt["designation_id"] is None and appt["father_name_en"] is None
    r = await client.post(
        f"/api/v1/appointments/{appt['id']}/issue", json={"version": appt["version"]}, headers=checker
    )
    assert r.status_code == 200, r.text
    appt = r.json()

    employee = {
        "date_of_birth": "1995-03-04",
        "gender": "male",
        "mobile": "01700017001",
        "home_district_id": m["district"],
        "name": {"name_en": "B170 Person", "father_name_en": "Father", "mother_name_en": "Mother"},
        "permanent_address": {"line_en": "Village B170"},
        "mailing_address": {"line_en": "House B170"},
    }
    # Joining without the service fields fails: the database needs them.
    r = await client.post(
        f"/api/v1/appointments/{appt['id']}/join",
        json={"version": appt["version"], "joined_on": "2026-01-10", "employee": employee},
        headers=checker,
    )
    assert r.status_code in (409, 422), r.text
    r = await client.post(
        f"/api/v1/appointments/{appt['id']}/join",
        json={
            "version": appt["version"],
            "joined_on": "2026-01-10",
            "employee": employee,
            "designation_id": m["officer"],
            "post_id": m["second_officer"],
            "class_id": m["permanent"],
        },
        headers=checker,
    )
    assert r.status_code == 200, r.text
    joined = r.json()["employee"]
    assert joined["employee_no"] and joined["posting"]["designation_id"] == m["officer"]
    assert joined["addresses"]["permanent"]["geo_district_id"] == m["district"]
    await as_user(auth_env.conn, auth_env.superadmin_id)
    code = await fetch_val(
        auth_env.conn, "SELECT file_post_code FROM hr.employees WHERE id = %s", (joined["id"],)
    )
    assert code == "0000"

    # Promotion order without order date, post or office.
    pmaker, _ = await two_users(auth_env, "b170p", "promotions")
    emp = await make_employee(auth_env, "B170-P", offices["branch_a"], "B170 Promoted")
    await employed(auth_env, emp)
    r = await client.post(
        "/api/v1/promotion-orders",
        json={
            "employee_id": str(emp),
            "to_designation_id": m["so"],
            "promotion_effective_date": "2026-02-01",
        },
        headers=pmaker,
    )
    assert r.status_code == 201, r.text
    order = r.json()
    assert order["to_office_id"] == str(offices["branch_a"]) and order["to_post_id"] == m["second_officer"]
    assert order["order_date"]

    # Charge handover without office, post or date.
    other = await make_employee(auth_env, "B170-T", offices["branch_a"], "B170 Taker")
    r = await client.post(
        "/api/v1/charge-handovers",
        json={"handed_over_by": str(emp), "taken_over_by": str(other)},
        headers=maker,
    )
    assert r.status_code == 201, r.text
    handover = r.json()
    assert handover["office_id"] == str(offices["branch_a"]) and handover["handover_date"]
    assert handover["handed_over_by_designation"]

    # Pay fixation with only the new basic pay: grade and step from the current scale.
    step = await fetch_one(
        auth_env.conn,
        "SELECT st.basic_poisha, g.id AS grade_id, st.step_no FROM hr.pay_grade_steps st"
        " JOIN hr.pay_grades g ON g.id = st.pay_grade_id JOIN hr.pay_scales s ON s.id = g.pay_scale_id"
        " WHERE s.is_current ORDER BY g.grade_no DESC, st.step_no LIMIT 1",
    )
    assert step is not None
    fixer, _ = await two_users(auth_env, "b170f", "pay_fixation")
    r = await client.post(
        "/api/v1/registers/fix.fix",
        json={
            "employee_id": str(emp),
            "fixation_kind": "initial",
            "effective_from": "2026-01-01",
            "basic_poisha": step["basic_poisha"],
        },
        headers=fixer,
    )
    assert r.status_code == 201, r.text
    assert r.json()["step_no"] == step["step_no"]
    r = await client.post(
        "/api/v1/registers/fix.fix",
        json={
            "employee_id": str(emp),
            "fixation_kind": "initial",
            "effective_from": "2026-01-01",
            "basic_poisha": 123,
        },
        headers=fixer,
    )
    assert r.status_code == 422 and "not a step" in r.json()["error"]["message"], r.text
