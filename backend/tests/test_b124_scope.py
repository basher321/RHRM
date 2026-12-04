"""b124: a zone user sees only the zone's employees of a division-wide run; a user without
payroll_runs view gets 403."""

from tests.conftest import AuthEnv
from tests.test_b35_list_search import hr_headers
from tests.test_b111_fixation import calendar, new_run, officer, pay_env, step


async def test_scope(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B124")
    client = auth_env.client
    in_a = await officer(auth_env, pe, "B124-1", "B124 Zone A")
    await officer(auth_env, pe, "B124-2", "B124 Zone B", office="branch_b")
    run = await new_run(auth_env, pe, await calendar(auth_env, pe))
    run = (await step(auth_env, pe.maker, run, "calculate")).json()
    assert run["employees"] == 2

    zone = await hr_headers(
        auth_env,
        "b124_zone",
        {"payroll_runs": ("view",), "employee_records": ("view",)},
        scope=("office_tree", pe.offices["zone_a"]),
    )
    r = await client.get(f"/api/v1/pay-runs/{run['id']}/employees", headers=zone)
    assert r.status_code == 200, r.text
    assert [x["employee_id"] for x in r.json()["items"]] == [str(in_a)]

    # office_tree filter for the HR user.
    r = await client.get(
        f"/api/v1/pay-runs/{run['id']}/employees",
        params={"office_tree": str(pe.offices["zone_b"])},
        headers=pe.maker,
    )
    assert r.status_code == 200 and r.json()["total"] == 1 and r.json()["items"][0]["employee_no"] == "B124-2"

    other = await hr_headers(auth_env, "b124_none", {"employee_records": ("view",)})
    for url in (
        f"/api/v1/pay-runs/{run['id']}/employees",
        "/api/v1/pay-runs",
        f"/api/v1/pay-runs/{run['id']}",
    ):
        r = await client.get(url, headers=other)
        assert r.status_code == 403, (url, r.text)
