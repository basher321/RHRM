"""b135: for an employee with finalised July and August 2050 runs, the broad sheet, the
monthly history and the certificate agree (2 x 41700 = 83400); the employee sees their own
certificate and history via /me."""

from tests.conftest import AuthEnv
from tests.test_b73_device_push import self_user
from tests.test_b111_fixation import pay_env
from tests.test_b132_tax_tables import basic_only_taxable, finalised_month, tax_officer, tax_year


async def test_tax_reports(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B135")
    client = auth_env.client
    await tax_year(auth_env, pe, 2050)
    await basic_only_taxable(auth_env)
    emp = await tax_officer(auth_env, pe, "B135-1")
    me = await self_user(auth_env, "b135_self", emp)
    await finalised_month(auth_env, pe, "2050-07", "2050-07-01", "2050-07-31")
    await finalised_month(auth_env, pe, "2050-08", "2050-08-01", "2050-08-31")
    q = {"fiscal_year": 2050, "employee_id": str(emp)}

    r = await client.get("/api/v1/tax/monthly-history", params=q, headers=pe.maker)
    assert r.status_code == 200, r.text
    months = r.json()["items"]
    assert [m["tax_deducted_poisha"] for m in months] == [41700, 41700]

    r = await client.get("/api/v1/tax/certificates", params=q, headers=pe.maker)
    cert = r.json()["items"][0]
    assert cert["total_tax_deducted_poisha"] == 83400 and cert["total_taxable_poisha"] == 2 * 5441000

    r = await client.get("/api/v1/tax/broad-sheet", params=q, headers=pe.maker)
    sheet = r.json()["items"][0]
    assert sheet["total_tax_deducted_poisha"] == 83400
    assert sheet["total_taxable_poisha"] == cert["total_taxable_poisha"]

    r = await client.get("/api/v1/tax/assessment", params=q, headers=pe.maker)
    assert r.status_code == 200 and r.json()["items"][0]["monthly_tds_poisha"] == 41700

    r = await client.get("/api/v1/me/tax/certificate", params={"fiscal_year": 2050}, headers=me)
    assert r.status_code == 200 and r.json()["total_tax_deducted_poisha"] == 83400
    r = await client.get("/api/v1/me/tax/history", params={"fiscal_year": 2050}, headers=me)
    assert r.status_code == 200 and len(r.json()) == 2
