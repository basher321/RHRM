"""b138: a screen run of the blood-group list for one division returns that division's rows
with labels and paging, and is logged in hr.report_runs."""

from app.db import fetch_val
from tests.conftest import AuthEnv
from tests.test_b137_catalogue import BLOOD, RUN, report_env


async def test_screen_run(auth_env: AuthEnv) -> None:
    offices, headers = await report_env(auth_env, "B138")
    client = auth_env.client
    body = {"params": {"office": str(offices["division"])}, "format": "screen", "page_size": 1}
    r = await client.post(RUN.format(code=BLOOD), json=body, headers=headers)
    assert r.status_code == 200, r.text
    out = r.json()
    assert out["total"] == 2 and len(out["rows"]) == 1 and out["page"] == 1
    labels = {c["name"]: c["label"] for c in out["columns"]}
    assert labels["blood_group"] == "Blood group" and labels["employee_no"] == "Employee no"
    r = await client.post(RUN.format(code=BLOOD), json={**body, "page": 2}, headers=headers)
    assert {x["employee_no"] for x in r.json()["rows"]} | {out["rows"][0]["employee_no"]} == {
        "B138-1",
        "B138-2",
    }

    r = await client.post(
        RUN.format(code=BLOOD), json={"params": {"office": str(offices["zone_a"])}}, headers=headers
    )
    assert [x["employee_no"] for x in r.json()["rows"]] == ["B138-1"]

    logged = await fetch_val(
        auth_env.conn,
        "SELECT count(*) FROM hr.report_runs WHERE report_code = %s AND output_format = 'screen' AND id = %s",
        (BLOOD, out["run_id"]),
    )
    assert logged == 1
