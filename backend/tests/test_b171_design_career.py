"""b171: the design's career forms - service book entry with the design's fields; stay /
cancel of a transfer by order no. with the action date; a December / June promotion row per
employee (cycle opened automatically); vacant post and information sheet registers; an ACR
by design category with period, office and due date worked out; rater replacement by
employee."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers, make_employee
from tests.test_b49_appointments import employed, ids, two_users

URL = "/api/v1/registers"


async def test_design_career(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B171")
    m = await ids(auth_env)
    client = auth_env.client
    emp = await make_employee(auth_env, "B171-1", offices["branch_a"], "B171 First")
    await employed(auth_env, emp)
    rater = await make_employee(auth_env, "B171-R", offices["branch_a"], "B171 Rater")
    rater2 = await make_employee(auth_env, "B171-S", offices["branch_a"], "B171 Rater Two")

    hr = await hr_headers(
        auth_env,
        "b171_hr",
        {
            r: ("view", "create", "edit", "approve")
            for r in ("service_events", "promotions", "acr", "employee_records")
        },
    )

    r = await client.post(
        f"{URL}/sb.sb",
        json={
            "employee_id": str(emp),
            "appointment_date": "1990-02-01",
            "grade_text": "Grade 9",
            "basic_poisha": 500000,
            "charge_sheet_text": "None",
            "termination_date": None,
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    assert r.json()["event_date"] == "1990-02-01" and r.json()["grade_text"] == "Grade 9"

    r = await client.post(
        f"{URL}/promo.cycle",
        json={
            "employee_id": str(emp),
            "cycle_month": 12,
            "cycle_year": 2026,
            "to_designation_id": m["so"],
            "result": "recommended",
            "remarks": "Board",
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    row = r.json()
    assert row["cycle_code"].startswith("2026-DEC-") and row["result"] == "recommended"

    r = await client.post(
        f"{URL}/promo.vac",
        json={"designation_id": m["officer"], "office_id": str(offices["branch_a"])},
        headers=hr,
    )
    assert r.status_code == 201, r.text
    vac = r.json()
    r = await client.post(
        f"{URL}/promo.vac/{vac['id']}/deactivate", json={"version": vac["version"]}, headers=hr
    )
    assert r.status_code == 200 and r.json()["is_active"] is False, r.text

    r = await client.post(f"{URL}/promo.info", json={"employee_id": str(emp), "comments": "Info"}, headers=hr)
    assert r.status_code == 201, r.text
    assert r.json()["employee_name_en"] == "B171 First"

    r = await client.post(
        f"{URL}/acr.acr",
        json={
            "employee_id": str(emp),
            "template_code": "officer_ho_v1",
            "acr_year": 2025,
            "rater_employee_id": str(rater),
            "comments": "Due",
        },
        headers=hr,
    )
    assert r.status_code == 201, r.text
    acr = r.json()
    assert acr["period_from"] == "2025-01-01" and acr["period_to"] == "2025-12-31"
    assert acr["office_id"] == str(offices["branch_a"]) and acr["template_code"] == "officer_ho_v1"

    r = await client.post(
        f"{URL}/acr.rater",
        json={"employee_id": str(emp), "new_employee_id": str(rater2), "reason": "Moved"},
        headers=hr,
    )
    assert r.status_code == 201, r.text
    assert r.json()["new_rater_no"] == "B171-S"

    # Stay / cancel by order no.
    maker, checker = await two_users(auth_env, "b171t", "transfers")
    r = await client.post(
        "/api/v1/transfer-orders",
        json={
            "order_date": "2026-03-01",
            "employee_id": str(emp),
            "to_office_id": str(offices["branch_b"]),
            "to_post_id": m["second_officer"],
        },
        headers=maker,
    )
    assert r.status_code == 201, r.text
    order = r.json()
    r = await client.post(
        f"/api/v1/transfer-orders/{order['id']}/issue", json={"version": order["version"]}, headers=checker
    )
    assert r.status_code == 200, r.text
    r = await client.post(
        "/api/v1/transfer-orders/stay-cancel",
        json={
            "order_no": order["order_no"],
            "action": "cancel",
            "action_date": "2026-03-05",
            "reason": "Not needed",
        },
        headers=maker,
    )
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "cancelled" and r.json()["action_date"] == "2026-03-05"
    r = await client.post(
        "/api/v1/transfer-orders/stay-cancel",
        json={"order_no": "NO-SUCH", "action": "cancel", "reason": "x"},
        headers=maker,
    )
    assert r.status_code == 404
