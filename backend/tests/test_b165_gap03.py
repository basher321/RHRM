"""b165 (spec 903, GAP-03 / GAP-05): charge sheet maker-checker, a draft charge sheet proposed from
a 1st-part audit observation, the show cause flow, a PF lien and a medical eligibility rule."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers
from tests.test_b73_device_push import staff

URL = "/api/v1/registers"
ALL = ("view", "create", "edit", "approve")


async def test_discipline_and_pf(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B165")
    employee = await staff(auth_env, "B165-1", offices["branch_a"], "B165 Charged")
    grants = {
        "disciplinary_cases": ALL,
        "audit_observations": ALL,
        "provident_fund": ALL,
        "medical_claims": ALL,
        "employee_records": ("view",),
    }
    maker = await hr_headers(auth_env, "b165_maker", grants)
    checker = await hr_headers(auth_env, "b165_checker", grants)
    client = auth_env.client

    # Charge sheet: draft by the maker, issued by the checker, then decided.
    cs = await client.post(
        f"{URL}/disc.cs",
        json={
            "order_date": "2026-11-01",
            "employee_id": str(employee),
            "allegations": "Loan irregularity",
            "source": "complaint",
        },
        headers=maker,
    )
    assert cs.status_code == 201, cs.text
    assert cs.json()["status"] == "draft" and cs.json()["order_no"]
    issued = await client.post(
        f"{URL}/disc.cs/{cs.json()['id']}/issue", json={"version": cs.json()["version"]}, headers=checker
    )
    assert issued.status_code == 200, issued.text
    decided = await client.post(
        f"{URL}/disc.cs/{cs.json()['id']}/decide",
        json={
            "version": issued.json()["version"],
            "decision": "warning",
            "decision_on": "2026-11-20",
            "decision_order_no": "B165-D1",
        },
        headers=checker,
    )
    assert decided.status_code == 200 and decided.json()["status"] == "decided", decided.text

    # A 1st-part observation proposes a draft charge sheet.
    obs = await client.post(
        f"{URL}/comp.comp",
        json={
            "raised_by_kind": "icc",
            "concerned_office_id": str(offices["branch_a"]),
            "proposed_part": "part_1",
            "description": "B165 irregular loan\nLoan sanctioned without documents",
        },
        headers=maker,
    )
    assert obs.status_code == 201, obs.text
    classified = await client.post(
        f"{URL}/comp.comp/{obs.json()['id']}/classify",
        json={"version": obs.json()["version"], "icc_part": "part_1"},
        headers=checker,
    )
    assert classified.status_code == 200, classified.text
    person = await client.post(
        f"{URL}/comp.comp.persons",
        json={"observation_id": obs.json()["id"], "employee_id": str(employee), "person_role": "responsible"},
        headers=maker,
    )
    assert person.status_code == 201, person.text
    proposed = await client.post(
        f"{URL}/comp.comp/{obs.json()['id']}/charge_sheet",
        json={"employee_id": str(employee), "allegations": "Sanctioned a loan without documents"},
        headers=maker,
    )
    assert proposed.status_code == 200, proposed.text
    drafts = await client.get(
        f"{URL}/disc.cs", params={"f.employee.eq": str(employee), "f.status.eq": "draft"}, headers=maker
    )
    assert drafts.json()["total"] == 1

    # Show cause: issue, reply, decide.
    sc = await client.post(
        f"{URL}/disc.sc",
        json={
            "to_office_id": str(offices["branch_a"]),
            "subject": "Late deposit",
            "details": "Explain the late deposit",
        },
        headers=maker,
    )
    assert sc.status_code == 201, sc.text
    sc_issued = await client.post(
        f"{URL}/disc.sc/{sc.json()['id']}/issue",
        json={"version": sc.json()["version"], "issue_date": "2026-11-02", "reply_due_date": "2026-11-12"},
        headers=checker,
    )
    assert sc_issued.status_code == 200, sc_issued.text
    replied = await client.post(
        f"{URL}/disc.sc/{sc.json()['id']}/reply",
        json={
            "version": sc_issued.json()["version"],
            "reply_text": "Bank holiday",
            "reply_received_on": "2026-11-10",
        },
        headers=maker,
    )
    assert replied.status_code == 200, replied.text
    sc_decided = await client.post(
        f"{URL}/disc.sc/{sc.json()['id']}/decide",
        json={"version": replied.json()["version"], "decision": "satisfactory"},
        headers=checker,
    )
    assert sc_decided.status_code == 200 and sc_decided.json()["status"] == "decided", sc_decided.text

    # PF lien on an account of the employee, then released.
    await as_user(auth_env.conn, auth_env.superadmin_id)
    account = await fetch_val(
        auth_env.conn,
        "INSERT INTO hr.pf_accounts (employee_id, alphabet, index_no, opened_on, first_posting_office_id)"
        " VALUES (%s, 'B', 'B-165', '2020-01-01', %s) RETURNING id",
        (employee, offices["branch_a"]),
    )
    lien = await client.post(
        f"{URL}/pf.lien",
        json={
            "account_id": str(account),
            "amount_poisha": 1000000,
            "reason": "Against house loan",
            "marked_on": "2026-11-01",
        },
        headers=maker,
    )
    assert lien.status_code == 201, lien.text
    released = await client.post(
        f"{URL}/pf.lien/{lien.json()['id']}/release",
        json={"version": lien.json()["version"], "released_on": "2026-11-20"},
        headers=checker,
    )
    assert released.status_code == 200 and released.json()["released_on"] == "2026-11-20", released.text

    # Medical eligibility rule under a claim type.
    new_type = await client.post(
        f"{URL}/set.claimtypes",
        json={"claim_type_code": "b165_type", "name_en": "B165 claim type"},
        headers=maker,
    )
    assert new_type.status_code == 201, new_type.text
    claim_type = new_type.json()["id"]
    rule = await client.post(
        f"{URL}/med.elig",
        json={
            "claim_type_id": str(claim_type),
            "grade_from": 19,
            "grade_to": 20,
            "covers": "both",
            "reimburse_bps": 8000,
            "max_per_claim_poisha": 5000000,
            "effective_from": "2031-01-01",
        },
        headers=maker,
    )
    assert rule.status_code == 201, rule.text
    rules = await client.get(
        f"{URL}/med.elig", params={"f.parent.eq": str(claim_type), "f.grade_from.eq": 19}, headers=maker
    )
    assert rules.status_code == 200 and rules.json()["total"] >= 1
    # The design's Claim Types and Rules form: claim type, eligible scale, maximum amount.
    design_rule = await client.post(
        f"{URL}/med.rules",
        json={
            "claim_type_id": str(claim_type),
            "eligible_scale": "Grade 10-12",
            "max_per_claim_poisha": 300000,
            "remarks": "Design rule",
        },
        headers=maker,
    )
    assert design_rule.status_code == 201, design_rule.text
    assert design_rule.json()["grade_from"] == 10 and design_rule.json()["grade_to"] == 12
    assert design_rule.json()["eligible_scale"] == "Grade 10-12"
