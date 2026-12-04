"""b133: an employee updates their own tax profile via /me; another employee's profile is
not visible to them."""

from tests.conftest import AuthEnv
from tests.test_b73_device_push import self_user
from tests.test_b111_fixation import officer, pay_env
from tests.test_b132_tax_tables import tax_year


async def test_tax_profile(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B133")
    client = auth_env.client
    await tax_year(auth_env, pe, 2090)
    emp = await officer(auth_env, pe, "B133-1", "B133 Officer")
    other = await officer(auth_env, pe, "B133-2", "B133 Other")
    me = await self_user(auth_env, "b133_self", emp)

    r = await client.put(
        f"/api/v1/employees/{other}/tax-profile",
        json={"fiscal_year": 2090, "area": "other_city"},
        headers=pe.maker,
    )
    assert r.status_code == 200, r.text

    r = await client.put(
        "/api/v1/me/tax/profile",
        json={"fiscal_year": 2090, "area": "city_corp", "declared_investment_poisha": 5000000},
        headers=me,
    )
    assert r.status_code == 200, r.text
    assert r.json()["employee_id"] == str(emp) and r.json()["area"] == "city_corp"
    assert r.json()["taxpayer_category"] == "general"

    r = await client.put(
        "/api/v1/me/tax/profile", json={"fiscal_year": 2090, "other_income_poisha": 100}, headers=me
    )
    assert r.json()["area"] == "city_corp" and r.json()["other_income_poisha"] == 100

    r = await client.get("/api/v1/me/tax/profile", params={"fiscal_year": 2090}, headers=me)
    assert r.status_code == 200 and r.json()["declared_investment_poisha"] == 5000000

    r = await client.get(f"/api/v1/employees/{other}/tax-profile", params={"fiscal_year": 2090}, headers=me)
    assert r.status_code == 403
    r = await client.get("/api/v1/tax/profiles", params={"fiscal_year": 2090}, headers=me)
    assert r.status_code == 403

    r = await client.get("/api/v1/tax/profiles", params={"fiscal_year": 2090}, headers=pe.maker)
    assert {x["employee_id"] for x in r.json()["items"]} >= {str(emp), str(other)}
