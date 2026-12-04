"""b136: closing tax year 2050 creates an approved income_tax payable for an employee whose
deductions exceed the recomputed tax (t199: 83400) and an income_tax_claim receivable for
one with large other income; changing that year's slabs afterwards gives 422."""

from tests.conftest import AuthEnv
from tests.test_b111_fixation import pay_env
from tests.test_b132_tax_tables import SLABS, basic_only_taxable, finalised_month, tax_officer, tax_year


async def test_tax_close(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B136")
    client = auth_env.client
    await tax_year(auth_env, pe, 2050)
    await basic_only_taxable(auth_env)
    e = await tax_officer(auth_env, pe, "B136-1")
    f = await tax_officer(auth_env, pe, "B136-2")
    await finalised_month(auth_env, pe, "2050-07", "2050-07-01", "2050-07-31")
    await finalised_month(auth_env, pe, "2050-08", "2050-08-01", "2050-08-31")
    r = await client.put(
        f"/api/v1/employees/{f}/tax-profile",
        json={"fiscal_year": 2050, "other_income_poisha": 200000000},
        headers=pe.maker,
    )
    assert r.status_code == 200, r.text

    r = await client.post("/api/v1/tax/years/2050/close", headers=pe.maker)
    assert r.status_code == 200, r.text
    items = {i["employee_id"]: i for i in r.json()["items"]}
    assert items[str(e)]["difference"] == -83400 and items[str(e)]["payable_id"]
    assert items[str(f)]["difference"] == 21254854 and items[str(f)]["receivable_id"]

    r = await client.get("/api/v1/payables", params={"f.employee.eq": str(e)}, headers=pe.maker)
    pay = r.json()["items"][0]
    assert (
        pay["payable_kind"] == "income_tax" and pay["amount_poisha"] == 83400 and pay["status"] == "approved"
    )
    r = await client.get("/api/v1/receivables", params={"f.employee.eq": str(f)}, headers=pe.maker)
    assert r.json()["items"][0]["receivable_kind"] == "income_tax_claim"

    r = await client.get("/api/v1/tax/years", params={"f.year.eq": 2050}, headers=pe.maker)
    assert r.json()["items"][0]["status"] == "closed"
    r = await client.put("/api/v1/tax/years/2050/slabs/general", json={"items": SLABS}, headers=pe.maker)
    assert r.status_code == 422 and "closed" in r.json()["error"]["message"]
