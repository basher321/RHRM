"""b129: approving a Tk 10,000 bill for an employee with an open Tk 6,000 T.A. advance
recovers the advance and creates a Tk 4,000 payable visible under /payables."""

from tests.conftest import AuthEnv
from tests.test_b35_list_search import hr_headers
from tests.test_b111_fixation import ALL, officer, pay_env


async def test_ta_advance(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B129")
    client = auth_env.client
    emp = await officer(auth_env, pe, "B129-1", "B129 Officer")
    approver = await hr_headers(
        auth_env, "b129_approver", {"salary_allowances": ALL, "employee_records": ("view",)}
    )

    r = await client.post(
        "/api/v1/receivables",
        json={
            "employee_id": str(emp),
            "receivable_kind": "advance_ta",
            "amount_poisha": 600000,
            "installment_poisha": 600000,
            "start_month": "2027-01-01",
            "reason": "T.A. advance",
        },
        headers=pe.maker,
    )
    assert r.status_code == 201, r.text
    adv = r.json()
    r = await client.post(
        f"/api/v1/receivables/{adv['id']}/approve", json={"version": adv["version"]}, headers=pe.checker
    )
    assert r.status_code == 200, r.text

    r = await client.post(
        "/api/v1/ta/bills",
        json={
            "employee_id": str(emp),
            "purpose": "Inspection",
            "lines": [
                {
                    "journey_date": "2026-10-10",
                    "from_place": "Rajshahi",
                    "to_place": "Bogura",
                    "travel_mode": "bus",
                    "fare_poisha": 1000000,
                }
            ],
        },
        headers=pe.maker,
    )
    assert r.status_code == 201, r.text
    bill = r.json()
    assert bill["amount_claimed_poisha"] == 1000000
    for user, name in ((pe.maker, "submit"), (pe.checker, "check"), (approver, "approve")):
        r = await client.post(
            f"/api/v1/ta/bills/{bill['id']}/{name}", json={"version": bill["version"]}, headers=user
        )
        assert r.status_code == 200, (name, r.text)
        bill = r.json()
    assert bill["advance_recovered_poisha"] == 600000 and bill["payable_id"]

    r = await client.get(f"/api/v1/receivables/{adv['id']}", headers=pe.maker)
    assert r.json()["status"] == "recovered" and r.json()["recovered_poisha"] == 600000

    r = await client.get("/api/v1/payables", params={"f.employee.eq": str(emp)}, headers=pe.maker)
    assert r.status_code == 200, r.text
    pays = r.json()["items"]
    assert len(pays) == 1 and pays[0]["id"] == bill["payable_id"]
    assert pays[0]["amount_poisha"] == 400000 and pays[0]["payable_kind"] == "ta_bill"
    assert pays[0]["status"] == "approved" and pays[0]["source_ref"] == bill["bill_no"]
