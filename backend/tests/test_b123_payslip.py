"""b123: the payslip lists lines in payslip order with totals; the employee sees their own
payslip through /me only after the run is finalised."""

from tests.conftest import AuthEnv
from tests.test_b73_device_push import self_user
from tests.test_b111_fixation import calendar, new_run, officer, pay_env, step


async def test_payslip(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B123")
    client = auth_env.client
    emp = await officer(auth_env, pe, "B123-1", "B123 Officer")
    me = await self_user(auth_env, "b123_self", emp)
    run = await new_run(auth_env, pe, await calendar(auth_env, pe))
    run = (await step(auth_env, pe.maker, run, "calculate")).json()

    r = await client.get(f"/api/v1/pay-runs/{run['id']}/payslips/{emp}", headers=pe.maker)
    assert r.status_code == 200, r.text
    slip = r.json()
    orders = [ln["payslip_order"] for ln in slip["lines"]]
    assert orders == sorted(orders)
    earnings = sum(ln["amount_poisha"] for ln in slip["lines"] if ln["component_kind"] == "earning")
    deductions = sum(ln["amount_poisha"] for ln in slip["lines"] if ln["component_kind"] == "deduction")
    assert slip["gross_poisha"] == earnings and slip["deductions_poisha"] == deductions
    assert slip["net_poisha"] == earnings - deductions and slip["net_taka"].startswith("Tk ")
    assert slip["employee_no"] == "B123-1" and slip["bank_last4"] == "0001"

    r = await client.get("/api/v1/me/payslips", headers=me)
    assert r.status_code == 200, r.text
    assert r.json() == []
    r = await client.get(f"/api/v1/me/payslips/{run['id']}", headers=me)
    assert r.status_code == 404

    run = (await step(auth_env, pe.checker, run, "approve")).json()
    assert (await step(auth_env, pe.checker, run, "finalise")).status_code == 200

    r = await client.get("/api/v1/me/payslips", headers=me)
    assert [x["run_id"] for x in r.json()] == [run["id"]]
    assert r.json()[0]["net_poisha"] == slip["net_poisha"]
    r = await client.get(f"/api/v1/me/payslips/{run['id']}", headers=me)
    assert r.status_code == 200, r.text
    assert r.json()["net_poisha"] == slip["net_poisha"] and len(r.json()["lines"]) == len(slip["lines"])

    r = await client.get("/api/v1/me/pay-history", headers=me)
    assert r.status_code == 200 and r.json()[0]["basic_poisha"] == 5441000

    # The self-service user cannot read the run's payslips directly.
    r = await client.get(f"/api/v1/pay-runs/{run['id']}/payslips/{emp}", headers=me)
    assert r.status_code == 403
