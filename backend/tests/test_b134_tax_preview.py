"""b134: the tax preview for July 2050 returns exemption, rebate, net tax and monthly TDS
equal to hr.compute_annual_tax on the run's taxable pay (t198: net tax raised to the city
minimum 500000, monthly TDS 41700); nothing is saved."""

from app.db import fetch_one, fetch_val
from tests.conftest import AuthEnv, as_user
from tests.test_b111_fixation import calendar, new_run, pay_env, step
from tests.test_b132_tax_tables import basic_only_taxable, tax_officer, tax_year


async def test_tax_preview(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B134")
    client = auth_env.client
    await tax_year(auth_env, pe, 2050)
    await basic_only_taxable(auth_env)
    emp = await tax_officer(auth_env, pe, "B134-1")
    run = await new_run(auth_env, pe, await calendar(auth_env, pe, "2050-07", "2050-07-01", "2050-07-31"))
    r = await step(auth_env, pe.maker, run, "calculate")
    assert r.status_code == 200, r.text

    await as_user(auth_env.conn, auth_env.superadmin_id)
    saved = await fetch_val(
        auth_env.conn, "SELECT count(*) FROM hr.tax_computations WHERE employee_id = %s", (emp,)
    )

    r = await client.get(
        f"/api/v1/employees/{emp}/tax-preview",
        params={"fiscal_year": 2050, "period_end": "2050-07-31"},
        headers=pe.maker,
    )
    assert r.status_code == 200, r.text
    got = r.json()
    assert got["current_taxable_poisha"] == 5441000 and got["months_left"] == 12
    assert got["exemption_poisha"] == 21761824 and got["net_tax_poisha"] == 500000
    assert got["monthly_tds_poisha"] == 41700

    await as_user(auth_env.conn, auth_env.superadmin_id)
    direct = await fetch_one(
        auth_env.conn,
        "SELECT * FROM hr.compute_annual_tax(%s, 2050::smallint, '2050-07-31', 5441000)",
        (emp,),
    )
    assert direct is not None
    for k in (
        "exemption_poisha",
        "rebate_poisha",
        "net_tax_poisha",
        "monthly_tds_poisha",
        "taxable_income_poisha",
    ):
        assert got[k] == direct[k], k
    count = await fetch_val(
        auth_env.conn, "SELECT count(*) FROM hr.tax_computations WHERE employee_id = %s", (emp,)
    )
    assert count == saved
