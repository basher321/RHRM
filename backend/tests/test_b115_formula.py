"""b115: formula check returns the names a valid formula uses and 'invalid formula' for one
with a quote; try evaluates the house-rent example to 2448500; the variables list has BASIC."""

from tests.conftest import AuthEnv
from tests.test_b35_list_search import hr_headers


async def test_formula_help(auth_env: AuthEnv) -> None:
    headers = await hr_headers(auth_env, "b115_pay", {"payroll_runs": ("view",)})
    client = auth_env.client

    r = await client.post(
        "/api/v1/pay-formulas/check", json={"formula": "ROUND(BASIC * 45 / 100, 100)"}, headers=headers
    )
    assert r.status_code == 200, r.text
    assert r.json()["valid"] is True and "BASIC" in r.json()["names"]

    r = await client.post("/api/v1/pay-formulas/check", json={"formula": "BASIC + 'x'"}, headers=headers)
    assert r.status_code == 200, r.text
    assert r.json()["valid"] is False and "invalid formula" in r.json()["message"]

    r = await client.post(
        "/api/v1/pay-formulas/try",
        json={"formula": "ROUND(BASIC * 45 / 100, 100)", "values": {"BASIC": 5441000}},
        headers=headers,
    )
    assert r.status_code == 200, r.text
    assert r.json()["value"] == 2448500

    r = await client.post(
        "/api/v1/pay-formulas/try", json={"formula": "BASIC + 'x'", "values": {}}, headers=headers
    )
    assert r.status_code == 422

    r = await client.get("/api/v1/pay-formulas/variables", headers=headers)
    assert r.status_code == 200
    assert any(v["code"] == "BASIC" for v in r.json())

    other = await hr_headers(auth_env, "b115_none", {"employee_records": ("view",)})
    r = await client.post("/api/v1/pay-formulas/check", json={"formula": "BASIC"}, headers=other)
    assert r.status_code == 403
