"""b132: a test tax year's slabs and rules are saved by an approver; the calculator gives
6750000 for Tk 10,00,000; a user without approve gets 403.

This module also holds the tax helpers used by b133-b136 (tax_year, tax_officer...)."""

import uuid
from typing import Any

from tests.conftest import AuthEnv, as_user
from tests.test_b35_list_search import hr_headers
from tests.test_b111_fixation import PayEnv, calendar, new_run, officer, step

SLABS: list[dict[str, Any]] = [
    {"slab_width_poisha": 35000000, "rate_bps": 0},
    {"slab_width_poisha": 10000000, "rate_bps": 500},
    {"slab_width_poisha": 40000000, "rate_bps": 1000},
    {"slab_width_poisha": None, "rate_bps": 1500},
]
RULES = {
    "exempt_bps": 3333,
    "exempt_cap_poisha": 45000000,
    "rebate_income_bps": 300,
    "rebate_investment_bps": 1500,
    "rebate_cap_poisha": 100000000,
    "min_tax_city_corp_poisha": 500000,
    "min_tax_other_city_poisha": 400000,
    "min_tax_other_area_poisha": 300000,
}


async def tax_year(auth_env: AuthEnv, pe: PayEnv, fy: int) -> None:
    """Year, general slabs and rules (the t198 test tables) through the API."""
    client = auth_env.client
    r = await client.post("/api/v1/tax/years", json={"fiscal_year": fy}, headers=pe.maker)
    assert r.status_code == 201, r.text
    r = await client.put(f"/api/v1/tax/years/{fy}/slabs/general", json={"items": SLABS}, headers=pe.maker)
    assert r.status_code == 200, r.text
    r = await client.put(f"/api/v1/tax/years/{fy}/rules", json=RULES, headers=pe.maker)
    assert r.status_code == 200, r.text


async def basic_only_taxable(auth_env: AuthEnv) -> None:
    """As in t198: only BASIC is taxable and INCOME_TAX is in officers_all."""
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "UPDATE hr.pay_components SET is_taxable = (component_code = 'BASIC')"
        " WHERE is_taxable OR component_code = 'BASIC'"
    )
    await auth_env.conn.execute(
        "INSERT INTO hr.pay_group_components (group_id, component_id)"
        " SELECT g.id, c.id FROM hr.pay_groups g, hr.pay_components c"
        " WHERE g.group_code = 'officers_all' AND c.component_code = 'INCOME_TAX'"
        " ON CONFLICT (group_id, component_id) DO NOTHING"
    )


async def tax_officer(auth_env: AuthEnv, pe: PayEnv, no: str, fy: int = 2050) -> uuid.UUID:
    """An officer born 2000, joined 2025, with a general / city_corp profile and declared
    investment Tk 1,00,000 for fy."""
    emp = await officer(auth_env, pe, no, f"{no} Officer", since="2025-01-01", born="2000-01-01")
    r = await auth_env.client.put(
        f"/api/v1/employees/{emp}/tax-profile",
        json={
            "fiscal_year": fy,
            "taxpayer_category": "general",
            "area": "city_corp",
            "declared_investment_poisha": 10000000,
        },
        headers=pe.maker,
    )
    assert r.status_code == 200, r.text
    return emp


async def finalised_month(auth_env: AuthEnv, pe: PayEnv, month: str, start: str, end: str) -> dict[str, Any]:
    run = await new_run(auth_env, pe, await calendar(auth_env, pe, month, start, end))
    r = await step(auth_env, pe.maker, run, "calculate")
    assert r.status_code == 200, r.text
    run = (await step(auth_env, pe.checker, r.json(), "approve")).json()
    r = await step(auth_env, pe.checker, run, "finalise")
    assert r.status_code == 200, r.text
    return r.json()


async def test_tax_tables(auth_env: AuthEnv) -> None:
    from tests.test_b111_fixation import pay_env  # noqa: PLC0415

    pe = await pay_env(auth_env, "B132")
    client = auth_env.client
    await tax_year(auth_env, pe, 2090)

    r = await client.get("/api/v1/tax/years/2090/slabs", params={"category": "general"}, headers=pe.maker)
    assert [(s["slab_order"], s["rate_bps"]) for s in r.json()] == [(1, 0), (2, 500), (3, 1000), (4, 1500)]
    r = await client.get("/api/v1/tax/years/2090/rules", headers=pe.maker)
    assert r.status_code == 200 and r.json()["exempt_bps"] == 3333

    r = await client.post(
        "/api/v1/tax/calculator",
        json={"fiscal_year": 2090, "category": "general", "income_poisha": 100000000},
        headers=pe.maker,
    )
    assert r.status_code == 200, r.text
    assert r.json()["tax_poisha"] == 6750000

    # Fewer slabs: the extra slab stays with rate 0 and never applies after the 'rest' slab.
    r = await client.put(
        "/api/v1/tax/years/2090/slabs/general",
        json={"items": [SLABS[0], {"slab_width_poisha": None, "rate_bps": 1000}]},
        headers=pe.maker,
    )
    assert r.status_code == 200, r.text
    r = await client.post(
        "/api/v1/tax/calculator",
        json={"fiscal_year": 2090, "category": "general", "income_poisha": 100000000},
        headers=pe.maker,
    )
    assert r.json()["tax_poisha"] == 6500000

    clerk = await hr_headers(auth_env, "b132_clerk", {"income_tax": ("view", "create", "edit")})
    r = await client.put("/api/v1/tax/years/2090/slabs/general", json={"items": SLABS}, headers=clerk)
    assert r.status_code == 403
    r = await client.post("/api/v1/tax/years", json={"fiscal_year": 2091}, headers=clerk)
    assert r.status_code in (403, 422)
