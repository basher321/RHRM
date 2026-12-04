"""b120: the inputs CSV dry run flags an amount with 3 decimals and an unknown code; a
commit with errors saves nothing; a clean commit saves the amounts in poisha exactly; PUT
inputs adds or updates amounts."""

from tests.conftest import AuthEnv
from tests.test_b111_fixation import calendar, new_run, officer, pay_env


async def test_inputs(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B120")
    client = auth_env.client
    h = pe.maker
    await officer(auth_env, pe, "B120-1", "B120 Officer")
    run = await new_run(auth_env, pe, await calendar(auth_env, pe))
    url = f"/api/v1/pay-runs/{run['id']}/inputs"

    bad = (
        "employee_no,component_code,amount_taka\nB120-1,ARREAR,1500.50\n"
        "B120-1,EDUCATION_ALLOW,10.555\nB120-1,NOPE,5\n"
    )
    for commit in ("false", "true"):
        r = await client.post(
            url + "/import",
            params={"commit": commit},
            files={"file": ("inputs.csv", bad.encode(), "text/csv")},
            headers=h,
        )
        assert r.status_code == 200, r.text
        body = r.json()
        assert body["rows"] == 3 and body["errors"] == 2 and body["saved"] == 0 and body["committed"] is False
        errs = {i["component_code"]: i["errors"] for i in body["items"]}
        assert errs["ARREAR"] == [] and "decimals" in errs["EDUCATION_ALLOW"][0] and errs["NOPE"]
    assert (await client.get(url, headers=h)).json() == []

    good = 'employee_no,component_code,amount_taka\nB120-1,ARREAR,"1,500.50"\nB120-1,EDUCATION_ALLOW,1000\n'
    r = await client.post(
        url + "/import",
        params={"commit": "true"},
        files={"file": ("inputs.csv", good.encode(), "text/csv")},
        headers=h,
    )
    assert r.status_code == 200, r.text
    assert r.json()["committed"] is True and r.json()["saved"] == 2

    r = await client.get(url, headers=h)
    amounts = {i["component_code"]: i["amount_poisha"] for i in r.json()}
    assert amounts == {"ARREAR": 150050, "EDUCATION_ALLOW": 100000}

    item = r.json()[0]
    r = await client.put(
        url,
        json={
            "items": [
                {"employee_id": item["employee_id"], "component_id": item["component_id"], "amount_poisha": 1}
            ]
        },
        headers=h,
    )
    assert r.status_code == 200, r.text
    assert {i["component_code"]: i["amount_poisha"] for i in r.json()}[item["component_code"]] == 1
