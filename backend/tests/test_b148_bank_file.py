"""b148: the bank file needs approve, has full account numbers in the file only, leaves out
held employees, writes a sensitive_reveals row, and the captured log has no account number."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user
from tests.test_b35_list_search import hr_headers
from tests.test_b111_fixation import calendar, new_run, officer, pay_env, step
from tests.test_b137_catalogue import file_of

REVEALS = "SELECT count(*) FROM hr.sensitive_reveals WHERE field_name = 'salary_statement_accounts'"


async def test_bank_file(auth_env: AuthEnv, log_lines: list[str]) -> None:
    pe = await pay_env(auth_env, "B148")
    client = auth_env.client
    await officer(auth_env, pe, "B148-1", "B148 Paid")
    await officer(auth_env, pe, "B148-2", "B148 Held", bank=False)
    run = await new_run(auth_env, pe, await calendar(auth_env, pe))
    run = (await step(auth_env, pe.maker, run, "calculate")).json()
    run = (await step(auth_env, pe.checker, run, "approve")).json()
    assert (await step(auth_env, pe.checker, run, "finalise")).status_code == 200
    url = f"/api/v1/pay-runs/{run['id']}/bank-file"

    viewer = await hr_headers(auth_env, "b148_viewer", {"payroll_runs": ("view", "edit")})
    r = await client.post(url, headers=viewer)
    assert r.status_code == 403, r.text

    await as_user(auth_env.conn, auth_env.superadmin_id)
    before = await fetch_val(auth_env.conn, REVEALS)
    log_lines.clear()
    r = await client.post(url, headers=pe.checker)
    assert r.status_code == 201, r.text
    assert "B148-1-0001" not in r.text and r.json()["employees"] == 1
    content = (await file_of(auth_env, pe.checker, r.json()["run_id"])).decode("utf-8-sig")
    lines = content.splitlines()
    assert lines[0].startswith("Bank salary file") and "Printed by b148_checker" in lines[0]
    assert lines[1] == "account_no,account_name,amount,reference,bank_name,branch_name,routing_no"
    assert len(lines) == 3 and lines[2].startswith("B148-1-0001,")
    assert f"{run['run_no']}-B148-1" in lines[2]
    assert "B148-2" not in content
    await as_user(auth_env.conn, auth_env.superadmin_id)
    assert await fetch_val(auth_env.conn, REVEALS) == before + 1
    assert not any("B148-1-0001" in line for line in log_lines)
