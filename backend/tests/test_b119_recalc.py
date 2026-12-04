"""b119: after HOUSE_RENT changes (a new version from the run's period), recalculating only
HOUSE_RENT changes its line; the BASIC line is untouched."""

from tests.conftest import AuthEnv
from tests.test_b111_fixation import calendar, new_run, officer, pay_env, step


async def test_recalculate(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B119")
    client = auth_env.client
    h = pe.maker
    emp = await officer(auth_env, pe, "B119-1", "B119 Officer")
    run = await new_run(auth_env, pe, await calendar(auth_env, pe))
    run = (await step(auth_env, h, run, "calculate")).json()

    async def lines() -> dict[str, dict[str, object]]:
        r = await client.get(f"/api/v1/pay-runs/{run['id']}/employees/{emp}", headers=h)
        assert r.status_code == 200, r.text
        return {ln["component_code"]: ln for ln in r.json()["lines"]}

    before = await lines()
    assert before["HOUSE_RENT"]["amount_poisha"] == 2448500

    comps = await client.get("/api/v1/pay-components", params={"f.code.eq": "HOUSE_RENT"}, headers=h)
    house = comps.json()["items"][0]
    r = await client.post(
        f"/api/v1/pay-components/{house['id']}/versions",
        json={
            "effective_from": "2026-11-01",
            "calc_type": "fixed",
            "fixed_poisha": 3000000,
            "processing_order": house["processing_order"],
            "proration": "none",
        },
        headers=h,
    )
    assert r.status_code == 201, r.text

    r = await client.post(
        f"/api/v1/pay-runs/{run['id']}/recalculate",
        json={"version": run["version"], "component_codes": ["HOUSE_RENT"]},
        headers=h,
    )
    assert r.status_code == 200, r.text
    after = await lines()
    assert after["HOUSE_RENT"]["amount_poisha"] == 3000000
    assert after["BASIC"]["id"] == before["BASIC"]["id"]
    assert after["BASIC"]["amount_poisha"] == before["BASIC"]["amount_poisha"]
    assert after["BASIC"]["updated_at"] == before["BASIC"]["updated_at"]

    r = await client.post(
        f"/api/v1/pay-runs/{run['id']}/recalculate",
        json={"version": r.json()["version"], "component_codes": []},
        headers=h,
    )
    assert r.status_code == 422
