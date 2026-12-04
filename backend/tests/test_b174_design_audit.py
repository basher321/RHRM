"""b174: the design's complaint / audit / disciplinary forms (migration 044) - an Audit
Observation with a proposed classification that a checker confirms; an internal audit para
with the branch answer and comments; a part-1 objection with a free-text charged employee;
a commercial audit para; a retired employee liability per branch; a Bangladesh Bank
monthly statement with counts worked out; and a T.A. bill with one amount claimed."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user
from tests.test_b35_list_search import hr_headers, make_employee
from tests.test_b111_fixation import officer, pay_env

URL = "/api/v1/registers"
ALL = ("view", "create", "edit", "approve")


async def test_design_audit(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B174")
    offices = pe.offices
    client = auth_env.client
    branch = str(offices["branch_a"])
    emp = await make_employee(auth_env, "B174-1", offices["branch_a"], "Karim B174")
    grants = {
        r: ALL for r in ("audit_observations", "disciplinary_cases", "salary_allowances", "employee_records")
    }
    maker = await hr_headers(auth_env, "b174_hr1", grants)
    checker = await hr_headers(auth_env, "b174_hr2", grants)

    # Audit Observation Register: classification is proposed, the checker confirms it.
    r = await client.post(
        f"{URL}/comp.comp",
        json={
            "raised_by_kind": "branch",
            "concerned_office_id": branch,
            "employee_id": str(emp),
            "proposed_part": "part_2",
            "description": "Cash book not balanced\nDetails follow.",
            "comments": "Urgent",
        },
        headers=maker,
    )
    assert r.status_code == 201, r.text
    obs = r.json()
    assert obs["classification"] == "part_2" and obs["design_status"] == "Open"
    assert obs["employee_name_en"] == "Karim B174" and obs["title"] == "Cash book not balanced"
    assert obs["date_received"]
    r = await client.post(f"{URL}/comp.comp/{obs['id']}/classify", json={}, headers=maker)
    assert r.status_code == 422, r.text  # the creator cannot classify
    r = await client.post(f"{URL}/comp.comp/{obs['id']}/classify", json={}, headers=checker)
    assert r.status_code == 200, r.text
    assert r.json()["icc_part"] == "part_2" and r.json()["status"] == "classified"

    # Internal Audit Report with the three answers / comments.
    r = await client.post(
        f"{URL}/disc.int",
        json={
            "concerned_office_id": branch,
            "duration_text": "Jan-Jun 2026",
            "title": "Loan files incomplete",
            "branch_answer": "Files completed",
            "controlling_authority_comment": "Checked",
        },
        headers=maker,
    )
    assert r.status_code == 201, r.text
    para = r.json()
    assert para["branch_answer"] == "Files completed" and para["controlling_authority_comment"] == "Checked"
    assert para["duration_text"] == "Jan-Jun 2026" and para["division_ho_comment"] is None
    r = await client.post(
        f"{URL}/disc.int/{para['id']}/respond",
        json={"response_level": "head_office", "response_text": "Settle"},
        headers=maker,
    )
    assert r.status_code == 200, r.text
    assert r.json()["division_ho_comment"] == "Settle"

    # Part-1 objection: charged employee as text, designation from the master.
    desig = await fetch_val(auth_env.conn, "SELECT id FROM hr.designations ORDER BY name_en LIMIT 1")
    r = await client.post(
        f"{URL}/disc.p1",
        json={
            "concerned_office_id": branch,
            "received_on": "2026-10-01",
            "audit_type_text": "Special audit",
            "description": "Fake vouchers",
            "charged_employee_text": "Mr. X",
            "charged_designation_id": str(desig),
            "dealing_officer_text": "Officer Y",
        },
        headers=maker,
    )
    assert r.status_code == 201, r.text
    p1 = r.json()
    assert (
        p1["employee_name_en"] == "Mr. X"
        and p1["designation_name_en"]
        and p1["audit_kind"] == "Special audit"
    )
    assert p1["report_received_on"] == "2026-10-01" and p1["dealing_officer"] == "Officer Y"
    r = await client.patch(
        f"{URL}/disc.p1/{p1['id']}", json={"version": p1["version"], "comments": "Sent"}, headers=maker
    )
    assert r.status_code == 200, r.text
    assert r.json()["comments"] == "Sent"

    # Commercial audit para.
    r = await client.post(
        f"{URL}/disc.ca",
        json={
            "concerned_office_id": branch,
            "duration_text": "FY 2025-26",
            "para_no": "7",
            "description": "Excess",
        },
        headers=maker,
    )
    assert r.status_code == 201, r.text
    assert r.json()["office_name"] and r.json()["para_no"] == "7"

    # Retired employees liabilities: per branch, no employee.
    r = await client.post(
        f"{URL}/disc.ret",
        json={
            "concerned_office_id": branch,
            "audit_type_text": "Internal",
            "para_no": "3",
            "title": "Unrecovered advance",
            "irregularity_amount_poisha": 500000,
        },
        headers=maker,
    )
    assert r.status_code == 201, r.text
    ret = r.json()
    assert ret["source"] == "register" and ret["outstanding_poisha"] == 500000
    r = await client.get(f"{URL}/disc.ret", params={"q": "Unrecovered advance"}, headers=maker)
    assert r.status_code == 200 and any(x["id"] == ret["id"] for x in r.json()["items"])

    # Bangladesh Bank statement: counts default (no BB audits here: zeros), may be entered.
    r = await client.post(f"{URL}/disc.bb", json={"office_id": branch, "received_paras": 4}, headers=maker)
    assert r.status_code == 201, r.text
    bb = r.json()
    assert bb["statement_month"].endswith("-01") and bb["received_paras"] == 4
    assert bb["unsettled_fy_start_paras"] == 0 and bb["unsettled_month_end_paras"] == 4
    r = await client.post(f"{URL}/disc.bb", json={"office_id": branch}, headers=maker)
    assert r.status_code in (409, 422), r.text  # one statement per branch and month

    # T.A. bill with one amount claimed (needs a grade for the DA rate: an officer).
    await as_user(auth_env.conn, auth_env.superadmin_id)
    ta_emp = await officer(auth_env, pe, "B174-2", "Rahim B174")
    r = await client.post(
        f"{URL}/sal.ta", json={"employee_id": str(ta_emp), "amount_claimed_poisha": 120000}, headers=maker
    )
    assert r.status_code == 201, r.text
    bill = r.json()
    assert bill["amount_claimed_poisha"] == 120000 and bill["office_id"] == branch and bill["purpose"]
    r = await client.post(
        f"{URL}/sal.ta/{bill['id']}/submit", json={"version": bill["version"]}, headers=maker
    )
    assert r.status_code == 200, r.text
