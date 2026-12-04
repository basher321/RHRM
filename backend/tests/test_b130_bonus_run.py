"""b130: POST /bonus-runs for the festival bonus creates a draft run with only
BONUS_FESTIVAL; calculating it on /pay-runs gives 1 basic to an officer in service since
2010 and 0 to one who joined in July 2026 (4 months)."""

from tests.conftest import AuthEnv
from tests.test_b111_fixation import officer, officers_payroll, pay_env, step


async def test_bonus_run(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B130")
    client = auth_env.client
    old = await officer(auth_env, pe, "B130-1", "B130 Senior")
    new = await officer(auth_env, pe, "B130-2", "B130 New", since="2026-07-20")

    r = await client.get("/api/v1/bonus-types", params={"f.code.eq": "festival"}, headers=pe.maker)
    assert r.status_code == 200 and r.json()["items"][0]["component_code"] == "BONUS_FESTIVAL"

    r = await client.post(
        "/api/v1/bonus-runs",
        json={
            "payroll_id": await officers_payroll(auth_env, pe),
            "bonus_code": "festival",
            "period_key": "B130-EIDF-2026",
            "pay_date": "2026-11-25",
            "office_scope_id": str(pe.offices["division"]),
        },
        headers=pe.maker,
    )
    assert r.status_code == 201, r.text
    run = r.json()
    assert run["status"] == "draft" and run["component_codes"] == ["BONUS_FESTIVAL"]

    r = await step(auth_env, pe.maker, run, "calculate")
    assert r.status_code == 200, r.text
    run = r.json()

    async def lines(emp: object) -> dict[str, int]:
        r = await client.get(f"/api/v1/pay-runs/{run['id']}/employees/{emp}", headers=pe.maker)
        assert r.status_code == 200, r.text
        return {ln["component_code"]: ln["amount_poisha"] for ln in r.json()["lines"]}

    senior = await lines(old)
    assert senior == {"BONUS_FESTIVAL": 5441000}
    assert (await lines(new)).get("BONUS_FESTIVAL", 0) == 0
