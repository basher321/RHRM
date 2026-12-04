"""b131: a second LFA run in the same fiscal year pays 0 to the same employee; the LFA list
shows one payment."""

from typing import Any

from tests.conftest import AuthEnv
from tests.test_b111_fixation import PayEnv, officer, officers_payroll, pay_env, step


async def lfa_run(auth_env: AuthEnv, pe: PayEnv, key: str, pay_date: str) -> dict[str, Any]:
    r = await auth_env.client.post(
        "/api/v1/bonus-runs",
        json={
            "payroll_id": await officers_payroll(auth_env, pe),
            "bonus_code": "lfa",
            "period_key": key,
            "pay_date": pay_date,
            "office_scope_id": str(pe.offices["division"]),
        },
        headers=pe.maker,
    )
    assert r.status_code == 201, r.text
    run = (await step(auth_env, pe.maker, r.json(), "calculate")).json()
    run = (await step(auth_env, pe.checker, run, "approve")).json()
    r = await step(auth_env, pe.checker, run, "finalise")
    assert r.status_code == 200, r.text
    return r.json()


async def test_lfa_once(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B131")
    client = auth_env.client
    emp = await officer(auth_env, pe, "B131-1", "B131 Officer")
    first = await lfa_run(auth_env, pe, "B131-LFA-1", "2026-08-20")
    second = await lfa_run(auth_env, pe, "B131-LFA-2", "2026-12-20")

    r = await client.get(f"/api/v1/pay-runs/{second['id']}/employees/{emp}", headers=pe.maker)
    assert {ln["component_code"]: ln["amount_poisha"] for ln in r.json()["lines"]}.get("BONUS_LFA", 0) == 0

    r = await client.get(
        "/api/v1/bonus-lists/lfa", params={"fiscal_year": 2026, "f.employee.eq": str(emp)}, headers=pe.maker
    )
    assert r.status_code == 200, r.text
    items = r.json()["items"]
    assert len(items) == 1 and items[0]["run_id"] == first["id"] and items[0]["amount_poisha"] == 5441000

    r = await client.get(
        "/api/v1/bonus-lists/bonus",
        params={"fiscal_year": 2026, "bonus_code": "lfa", "f.employee.eq": str(emp)},
        headers=pe.maker,
    )
    assert r.status_code == 200 and r.json()["total"] == 1
