"""b173: the design's fund forms - a PF index with only the index no. and employee (alphabet,
entry date and first posting worked out); a PF chart row per member (the office's chart of
the half-year opened); a PF advance without date or purpose; a loan application then its
sanction found from the employee; a PRL sanction with the period worked out; a donation
without beneficiary; a T.A. bill with the claimed amount."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user
from tests.test_b35_list_search import hr_headers, make_employee
from tests.test_b111_fixation import officer, pay_env

URL = "/api/v1/registers"


async def test_design_funds(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B173")
    offices = pe.offices
    client = auth_env.client
    emp = await officer(auth_env, pe, "B173-1", "Rahim B173")
    member = await make_employee(auth_env, "B173-2", offices["branch_a"], "Rafiq B173")
    grants = (
        "provident_fund",
        "loans",
        "superannuation",
        "welfare_fund",
        "salary_allowances",
        "employee_records",
        "pay_fixation",
    )
    hr = await hr_headers(auth_env, "b173_hr", {r: ("view", "create", "edit", "approve") for r in grants})

    r = await client.post(
        f"{URL}/pf.idx", json={"employee_id": str(member), "index_no": "R-17301"}, headers=hr
    )
    assert r.status_code == 201, r.text
    account = r.json()
    assert account["alphabet"] == "R" and account["first_posting_office_id"] == str(offices["branch_a"])
    assert account["opened_on"] and account["father_name_en"] == "Test Father"

    r = await client.post(f"{URL}/pf.idx", json={"employee_id": str(member), "index_no": "17302"}, headers=hr)
    assert r.status_code == 422 and "alphabet" in r.text

    r = await client.post(
        f"{URL}/pf.chart",
        json={"account_id": account["id"], "period": "JJ", "basic_poisha": 3000000, "rate_bps": 1000},
        headers=hr,
    )
    assert r.status_code == 201, r.text
    line = r.json()
    assert line["half_key"].endswith("-JJ") and line["status"] == "draft"
    assert line["current_poisha"] == 1800000 and line["office_id"] == str(offices["branch_a"])

    await as_user(auth_env.conn, auth_env.superadmin_id)
    own = await fetch_val(auth_env.conn, "SELECT id FROM hr.pf_accounts WHERE employee_id = %s", (emp,))
    r = await client.post(
        f"{URL}/adv.adv",
        json={"account_id": str(own), "advance_kind": "refundable", "requested_poisha": 10000},
        headers=hr,
    )
    assert r.status_code == 201, r.text
    assert r.json()["purpose"] and r.json()["applied_on"]

    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "UPDATE hr.employees SET confirmation_date = '2012-01-01' WHERE id = %s", (emp,)
    )
    loan_type = await fetch_val(
        auth_env.conn, "SELECT id FROM hr.loan_types WHERE is_active ORDER BY sort_order LIMIT 1"
    )
    r = await client.post(
        f"{URL}/loan.app",
        json={"employee_id": str(emp), "loan_type_id": str(loan_type), "requested_amount_poisha": 1000000},
        headers=hr,
    )
    assert r.status_code == 201, r.text
    assert r.json()["requested_installments"] and r.json()["applied_on"]
    r = await client.post(
        f"{URL}/loan.san",
        json={"employee_id": str(emp), "sanction_date": "2026-11-20", "sanctioned_amount_poisha": 900000},
        headers=hr,
    )
    assert r.status_code == 201, r.text
    assert r.json()["loan_type_id"] == str(loan_type) and r.json()["interest_bps"] is not None

    # PRL dates follow the date of birth (trigger): put the PRL start about 3 months ahead,
    # inside the 6-month despatch window.
    await auth_env.conn.execute(
        "UPDATE hr.employees SET date_of_birth = (date_trunc('month', current_date) + interval '3 months'"
        " - make_interval(years => hr.param('retirement_age_years')::int))::date WHERE id = %s",
        (emp,),
    )
    prl_from = await fetch_val(
        auth_env.conn, "SELECT prl_start_date::text FROM hr.employees WHERE id = %s", (emp,)
    )
    prl_to = await fetch_val(
        auth_env.conn, "SELECT retirement_date::text FROM hr.employees WHERE id = %s", (emp,)
    )
    r = await client.post(
        f"{URL}/sup.prl", json={"employee_id": str(emp), "despatch_no": "DSP-B173"}, headers=hr
    )
    assert r.status_code == 201, r.text
    prl = r.json()
    assert prl["prl_from"] == prl_from and prl["prl_to"] == prl_to and prl["prl_period"]

    # Post-retirement donation: the employee must be retired. No Effective Date sent:
    # today, and the monthly range runs for the scheme's maximum months.
    await auth_env.conn.execute(
        "UPDATE hr.employees SET current_status_id = (SELECT id FROM hr.employment_statuses"
        " WHERE status_code = 'retired') WHERE id = %s",
        (emp,),
    )
    scheme = await fetch_val(
        auth_env.conn, "SELECT id FROM hr.welfare_schemes WHERE scheme_code = 'monthly_post_retirement'"
    )
    r = await client.post(
        f"{URL}/wel.don",
        json={"employee_id": str(emp), "scheme_id": str(scheme), "amount_poisha": 300000, "comments": "Help"},
        headers=hr,
    )
    assert r.status_code == 201, r.text
    don = r.json()
    assert don["beneficiary_name"] == "Rahim B173" and don["beneficiary_relation"] == "self"
    assert don["event_date"] and don["month_from"] and don["month_to"] > don["month_from"]
    await auth_env.conn.execute(
        "UPDATE hr.employees SET current_status_id = (SELECT id FROM hr.employment_statuses"
        " WHERE status_code = 'employed') WHERE id = %s",
        (emp,),
    )

    r = await client.post(
        f"{URL}/sal.ta", json={"employee_id": str(emp), "amount_claimed_poisha": 120000}, headers=hr
    )
    assert r.status_code == 201, r.text
    assert r.json()["office_id"] == str(offices["branch_a"]) and r.json()["purpose"]
