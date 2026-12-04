"""b125: a finalised run's salary statement shows masked accounts and the held comment; the
full account numbers need approve on payroll_runs, write a reveal row and never reach the
logs."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user
from tests.test_b35_list_search import hr_headers
from tests.test_b111_fixation import calendar, new_run, officer, pay_env, step

REVEALS = "SELECT count(*) FROM hr.sensitive_reveals WHERE field_name = 'salary_statement_accounts'"


async def test_salary_statement(auth_env: AuthEnv, log_lines: list[str]) -> None:
    pe = await pay_env(auth_env, "B125")
    client = auth_env.client
    paid = await officer(auth_env, pe, "B125-1", "B125 Paid")
    await officer(auth_env, pe, "B125-2", "B125 Held", bank=False)
    run = await new_run(auth_env, pe, await calendar(auth_env, pe))
    run = (await step(auth_env, pe.maker, run, "calculate")).json()
    run = (await step(auth_env, pe.checker, run, "approve")).json()
    assert (await step(auth_env, pe.checker, run, "finalise")).status_code == 200

    url = f"/api/v1/pay-runs/{run['id']}/salary-statement"
    r = await client.get(url, headers=pe.maker)
    assert r.status_code == 200, r.text
    rows = {x["employee_no"]: x for x in r.json()["items"]}
    assert rows["B125-1"]["account"] == "Rajshahi Krishi Unnayan Bank ****0001"
    assert rows["B125-1"]["comments"] is None and rows["B125-1"]["sl_no"] >= 1
    assert rows["B125-2"]["account"] is None and "bank" in rows["B125-2"]["comments"].lower()
    assert "B125-1-0001" not in r.text

    viewer = await hr_headers(
        auth_env, "b125_viewer", {"payroll_runs": ("view",), "salary_allowances": ("view",)}
    )
    r = await client.post(url + "/full-accounts", headers=viewer)
    assert r.status_code == 403, r.text

    await as_user(auth_env.conn, auth_env.superadmin_id)
    before = await fetch_val(auth_env.conn, REVEALS)
    log_lines.clear()
    r = await client.post(url + "/full-accounts", headers=pe.checker)
    assert r.status_code == 200, r.text
    assert r.headers["cache-control"] == "no-store"
    full = {x["employee_id"]: x for x in r.json()["items"]}
    assert full[str(paid)]["account_no"] == "B125-1-0001"
    await as_user(auth_env.conn, auth_env.superadmin_id)
    assert await fetch_val(auth_env.conn, REVEALS) == before + 1
    assert not any("B125-1-0001" in line for line in log_lines)
