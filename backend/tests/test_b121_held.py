"""b121: an employee without a bank account is held with the reason, listed as an exception
and gets no postings when the run is finalised; the paid employee gets PF postings."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user
from tests.test_b111_fixation import calendar, new_run, officer, pay_env, step

PF_ROWS = (
    "SELECT count(*) FROM hr.pf_ledger l JOIN hr.pf_accounts a ON a.id = l.account_id"
    " WHERE a.employee_id = %s"
)


async def test_held(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B121")
    client = auth_env.client
    paid = await officer(auth_env, pe, "B121-1", "B121 Paid")
    held = await officer(auth_env, pe, "B121-2", "B121 Held", bank=False)
    run = await new_run(auth_env, pe, await calendar(auth_env, pe))
    run = (await step(auth_env, pe.maker, run, "calculate")).json()
    assert run["employees"] == 2 and run["held"] == 1

    r = await client.get(
        f"/api/v1/pay-runs/{run['id']}/employees", params={"f.held.eq": "true"}, headers=pe.maker
    )
    assert r.status_code == 200, r.text
    rows = r.json()["items"]
    assert [x["employee_id"] for x in rows] == [str(held)]
    assert "bank" in rows[0]["hold_reason"].lower()

    r = await client.get(f"/api/v1/pay-runs/{run['id']}/exceptions", headers=pe.maker)
    assert any(x["employee_id"] == str(held) and x["exception_kind"] == "held" for x in r.json())

    run = (await step(auth_env, pe.checker, run, "approve")).json()
    r = await step(auth_env, pe.checker, run, "finalise")
    assert r.status_code == 200, r.text

    await as_user(auth_env.conn, auth_env.superadmin_id)
    assert await fetch_val(auth_env.conn, PF_ROWS, (held,)) == 0
    assert await fetch_val(auth_env.conn, PF_ROWS, (paid,)) > 0
