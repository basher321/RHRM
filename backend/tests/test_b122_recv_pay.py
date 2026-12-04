"""b122: a salary advance receivable (approved by a second user) is recovered over two
finalised runs; a payable paid by bank is marked paid manually; a payroll payable cannot be
marked paid here."""

from typing import Any

from tests.conftest import AuthEnv
from tests.test_b111_fixation import PayEnv, calendar, new_run, officer, pay_env, step


async def finalise(auth_env: AuthEnv, pe: PayEnv, cal: dict[str, Any]) -> None:
    run = await new_run(auth_env, pe, cal)
    run = (await step(auth_env, pe.maker, run, "calculate")).json()
    run = (await step(auth_env, pe.checker, run, "approve")).json()
    r = await step(auth_env, pe.checker, run, "finalise")
    assert r.status_code == 200, r.text


async def test_receivables_payables(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B122")
    client = auth_env.client
    emp = await officer(auth_env, pe, "B122-1", "B122 Officer")

    r = await client.post(
        "/api/v1/receivables",
        json={
            "employee_id": str(emp),
            "receivable_kind": "advance_salary",
            "amount_poisha": 200000,
            "installment_poisha": 100000,
            "start_month": "2026-11-01",
            "reason": "Salary advance",
        },
        headers=pe.maker,
    )
    assert r.status_code == 201, r.text
    rec = r.json()
    r = await client.post(
        f"/api/v1/receivables/{rec['id']}/approve", json={"version": rec["version"]}, headers=pe.maker
    )
    assert r.status_code in (403, 422)
    r = await client.post(
        f"/api/v1/receivables/{rec['id']}/approve", json={"version": rec["version"]}, headers=pe.checker
    )
    assert r.status_code == 200 and r.json()["status"] == "approved"

    await finalise(auth_env, pe, await calendar(auth_env, pe))
    r = await client.get(f"/api/v1/receivables/{rec['id']}", headers=pe.maker)
    assert r.json()["recovered_poisha"] == 100000 and r.json()["status"] == "approved"

    await finalise(auth_env, pe, await calendar(auth_env, pe, "2026-12", "2026-12-01", "2026-12-31"))
    r = await client.get(f"/api/v1/receivables/{rec['id']}", headers=pe.maker)
    assert r.json()["recovered_poisha"] == 200000 and r.json()["status"] == "recovered"

    r = await client.get(f"/api/v1/employees/{emp}/receivables", headers=pe.maker)
    assert [x["id"] for x in r.json()] == [rec["id"]]

    async def payable(via: str) -> dict[str, Any]:
        r = await client.post(
            "/api/v1/payables",
            json={
                "employee_id": str(emp),
                "payable_kind": "misc",
                "amount_poisha": 50000,
                "pay_via": via,
                "reason": "Refund",
            },
            headers=pe.maker,
        )
        assert r.status_code == 201, r.text
        r = await client.post(
            f"/api/v1/payables/{r.json()['id']}/approve",
            json={"version": r.json()["version"]},
            headers=pe.checker,
        )
        assert r.status_code == 200, r.text
        return r.json()

    bank = await payable("bank")
    r = await client.post(
        f"/api/v1/payables/{bank['id']}/mark-paid",
        json={"version": bank["version"], "paid_on": "2026-12-05"},
        headers=pe.maker,
    )
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "paid" and r.json()["paid_on"] == "2026-12-05"

    via_payroll = await payable("payroll")
    r = await client.post(
        f"/api/v1/payables/{via_payroll['id']}/mark-paid",
        json={"version": via_payroll["version"], "paid_on": "2026-12-05"},
        headers=pe.maker,
    )
    assert r.status_code == 422
