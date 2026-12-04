"""b112: the annual increment dry run returns outcomes and counts; the real run creates a
batch; issuing the batch (second user) moves the employee one step up; a second real run
for the same year gives the database message."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user
from tests.test_b111_fixation import officer, pay_env

URL = "/api/v1/pay-fixations/increment-run"


async def test_increment_run(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B112")
    client = auth_env.client
    emp = await officer(auth_env, pe, "B112-1", "B112 Officer")
    await as_user(auth_env.conn, auth_env.superadmin_id)
    month = int(await fetch_val(auth_env.conn, "SELECT hr.param('increment_month')"))
    day = int(await fetch_val(auth_env.conn, "SELECT hr.param('increment_day')"))
    when = f"2031-{month:02d}-{day:02d}"

    r = await client.post(
        URL,
        json={"increment_date": "2031-02-30" if month != 2 else "2031-03-31", "dry_run": True},
        headers=pe.maker,
    )
    assert r.status_code == 422

    r = await client.post(URL, json={"increment_date": when, "dry_run": True}, headers=pe.maker)
    assert r.status_code == 200, r.text
    body = r.json()
    mine = [i for i in body["items"] if i["employee_id"] == str(emp)]
    assert len(mine) == 1 and mine[0]["outcome"] == "increment" and mine[0]["to_step"] == 2
    assert body["counts"]["increment"] >= 1 and "batch_id" not in body

    r = await client.post(URL, json={"increment_date": when, "dry_run": False}, headers=pe.maker)
    assert r.status_code == 200, r.text
    batch_id = r.json()["batch_id"]
    assert batch_id

    r = await client.get(f"/api/v1/pay-fixation-batches/{batch_id}", headers=pe.maker)
    assert r.status_code == 200, r.text
    batch = r.json()
    assert batch["status"] == "draft" and any(f["employee_id"] == str(emp) for f in batch["fixations"])

    r = await client.post(
        f"/api/v1/pay-fixation-batches/{batch_id}/issue",
        json={"version": batch["version"]},
        headers=pe.checker,
    )
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "issued"

    r = await client.get(f"/api/v1/employees/{emp}/pay-on", params={"date": when}, headers=pe.maker)
    assert (
        r.status_code == 200 and r.json()["step_no"] == 2 and r.json()["fixation_kind"] == "annual_increment"
    )

    r = await client.post(URL, json={"increment_date": when, "dry_run": False}, headers=pe.maker)
    assert r.status_code in (409, 422), r.text
    assert "already exists" in r.json()["error"]["message"]
