"""b147: a transfer order and a payslip render to PDF with the letterhead and stamp; a user
who cannot see the record gets 404; the employee downloads their own payslip PDF."""

from typing import Any

from tests.conftest import AuthEnv
from tests.test_b35_list_search import hr_headers, make_employee
from tests.test_b49_appointments import employed, ids, two_users
from tests.test_b73_device_push import self_user
from tests.test_b111_fixation import calendar, new_run, officer, pay_env, step
from tests.test_b137_catalogue import file_of
from tests.test_b140_pdf import pdf_text


async def letter(auth_env: AuthEnv, headers: dict[str, str], code: str, record: Any) -> Any:
    return await auth_env.client.post(
        f"/api/v1/letters/{code}/generate", json={"record_id": str(record), "format": "pdf"}, headers=headers
    )


async def test_letters(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B147")
    client = auth_env.client
    m = await ids(auth_env)
    emp = await make_employee(auth_env, "B147-T", pe.offices["branch_a"], "B147 Mover")
    await employed(auth_env, emp)
    maker, _checker = await two_users(auth_env, "b147t", "transfers")
    r = await client.post(
        "/api/v1/transfer-orders",
        json={
            "order_date": "2026-03-01",
            "employee_id": str(emp),
            "to_office_id": str(pe.offices["branch_b"]),
            "to_post_id": m["second_officer"],
            "reason": "Administrative",
        },
        headers=maker,
    )
    assert r.status_code == 201, r.text
    order = r.json()

    r = await letter(auth_env, maker, "transfer_order", order["id"])
    assert r.status_code == 202, r.text
    text = pdf_text(await file_of(auth_env, maker, r.json()["run_id"]))
    assert "Rajshahi Krishi Unnayan Bank" in text and "B147 Mover" in text and "B147 branch_b" in text
    assert "Printed by b147t_maker" in text and "Page 1 of" in text

    # A user of zone B cannot see an order for an employee of zone A.
    zone_b = await hr_headers(
        auth_env, "b147_zoneb", {"transfers": ("view",)}, scope=("office_tree", pe.offices["zone_b"])
    )
    r = await letter(auth_env, zone_b, "transfer_order", order["id"])
    assert r.status_code == 404, r.text

    # Payslip of a calculated run.
    paid = await officer(auth_env, pe, "B147-1", "B147 Officer")
    run = await new_run(auth_env, pe, await calendar(auth_env, pe))
    run = (await step(auth_env, pe.maker, run, "calculate")).json()
    r = await client.get(f"/api/v1/pay-runs/{run['id']}/employees/{paid}", headers=pe.maker)
    run_employee = r.json()["id"]
    r = await letter(auth_env, pe.maker, "payslip", run_employee)
    assert r.status_code == 202, r.text
    text = pdf_text(await file_of(auth_env, pe.maker, r.json()["run_id"]))
    assert (
        "Payslip" in text and "B147 Officer" in text and "Net pay" in text and "Printed by b147_maker" in text
    )

    # The employee's own payslip PDF, only after finalisation.
    me = await self_user(auth_env, "b147_self", paid)
    r = await client.get(f"/api/v1/me/payslips/{run['id']}/pdf", headers=me)
    assert r.status_code == 404
    run = (await step(auth_env, pe.checker, run, "approve")).json()
    assert (await step(auth_env, pe.checker, run, "finalise")).status_code == 200
    r = await client.get(f"/api/v1/me/payslips/{run['id']}/pdf", headers=me)
    assert r.status_code == 200, r.text
    assert r.content.startswith(b"%PDF") and "B147 Officer" in pdf_text(r.content)
