"""b127: a DA rate overlapping an open rate for the same grades gives the database message;
after closing the open rate the new one is saved."""

from tests.conftest import AuthEnv
from tests.test_b111_fixation import pay_env

URL = "/api/v1/ta/da-rates"


async def test_da_rates(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B127")
    client = auth_env.client
    h = pe.maker
    new = {"grade_from": 6, "grade_to": 9, "da_per_day_poisha": 120000, "effective_from": "2090-01-01"}

    r = await client.post(URL, json=new, headers=h)
    assert r.status_code == 422, r.text
    assert (
        "ta_da_rates_no_overlap" in r.json()["error"]["message"] or "conflict" in r.json()["error"]["message"]
    )

    r = await client.get(URL, params={"page_size": 200}, headers=h)
    assert r.status_code == 200, r.text
    for rate in r.json()["items"]:
        if rate["effective_to"] is None and rate["grade_from"] <= 9 and rate["grade_to"] >= 6:
            p = await client.patch(
                f"{URL}/{rate['id']}",
                json={"version": rate["version"], "effective_to": "2090-01-01"},
                headers=h,
            )
            assert p.status_code == 200, p.text

    r = await client.post(URL, json=new, headers=h)
    assert r.status_code == 201, r.text
    assert r.json()["da_per_day_poisha"] == 120000
