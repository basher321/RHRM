"""b118: a run is created, calculated (summary and lines), reset, calculated again (attempt
2), and approved and finalised by a second user; the creator cannot approve; a finalised run
no longer changes."""

from tests.conftest import AuthEnv
from tests.test_b111_fixation import calendar, new_run, officer, pay_env, step


async def test_run_flow(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B118")
    client = auth_env.client
    emp = await officer(auth_env, pe, "B118-1", "B118 Officer")
    cal = await calendar(auth_env, pe)
    run = await new_run(auth_env, pe, cal)
    assert run["status"] == "draft" and run["run_no"]

    r = await client.get(f"/api/v1/pay-runs/{run['id']}", headers=pe.maker)
    assert r.status_code == 200 and r.json()["allowed_actions"] == ["calculate", "cancel"]

    # A stale version is refused.
    r = await client.post(
        f"/api/v1/pay-runs/{run['id']}/calculate",
        json={"version": "2000-01-01T00:00:00+00:00"},
        headers=pe.maker,
    )
    assert r.status_code == 409

    r = await step(auth_env, pe.maker, run, "calculate")
    assert r.status_code == 200, r.text
    run = r.json()
    assert run["status"] == "calculated" and run["attempt_no"] == 0 and run["employees"] == 1
    assert run["processed"] == 1 and run["net_poisha"] == run["gross_poisha"] - run["deductions_poisha"]
    assert run["component_totals"]["BASIC"] == 5441000
    assert run["allowed_actions"] == ["recalculate", "reset", "approve"]

    r = await client.get(f"/api/v1/pay-runs/{run['id']}/employees", headers=pe.maker)
    assert r.status_code == 200 and r.json()["total"] == 1
    row = r.json()["items"][0]
    assert row["employee_no"] == "B118-1" and row["held"] is False

    r = await client.get(f"/api/v1/pay-runs/{run['id']}/employees/{emp}", headers=pe.maker)
    lines = {ln["component_code"]: ln["amount_poisha"] for ln in r.json()["lines"]}
    assert lines["BASIC"] == 5441000 and lines["HOUSE_RENT"] == 2448500

    r = await client.get(f"/api/v1/pay-runs/{run['id']}/component-totals", headers=pe.maker)
    assert {t["component_code"]: t["total_poisha"] for t in r.json()}["BASIC"] == 5441000

    r = await step(auth_env, pe.maker, run, "reset")
    assert r.status_code == 200, r.text
    run = r.json()
    assert run["status"] == "draft" and run["employees"] == 0

    r = await step(auth_env, pe.maker, run, "calculate")
    run = r.json()
    # Second attempt: attempt_no counts the resets.
    assert run["status"] == "calculated" and run["attempt_no"] == 1

    r = await step(auth_env, pe.maker, run, "approve")
    assert r.status_code in (403, 422), r.text
    assert "creator" in r.json()["error"]["message"].lower()

    r = await step(auth_env, pe.checker, run, "approve")
    assert r.status_code == 200, r.text
    run = r.json()
    assert run["status"] == "approved" and run["approved_by"]

    r = await step(auth_env, pe.checker, run, "finalise")
    assert r.status_code == 200, r.text
    run = r.json()
    assert run["status"] == "finalised" and run["allowed_actions"] == []

    r = await step(auth_env, pe.checker, run, "reset")
    assert r.status_code == 422, r.text

    r = await client.get(
        "/api/v1/pay-runs", params={"f.status.eq": "finalised", "f.calendar.eq": cal["id"]}, headers=pe.maker
    )
    assert r.status_code == 200 and [i["id"] for i in r.json()["items"]] == [run["id"]]
