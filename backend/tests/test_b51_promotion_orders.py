"""b51: a promotion to the same or a lower designation fails; in the same office an issued
order joins directly; to another office it needs a release first."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import make_employee
from tests.test_b49_appointments import employed, ids, two_users

URL = "/api/v1/promotion-orders"


async def test_promotion_flow(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B51")
    m = await ids(auth_env)
    emp = await make_employee(auth_env, "B51-1", offices["branch_a"], "B51 Person")
    await employed(auth_env, emp)
    emp2 = await make_employee(auth_env, "B51-2", offices["branch_a"], "B51 Second")
    await employed(auth_env, emp2)
    maker, checker = await two_users(auth_env, "b51", "promotions")
    client = auth_env.client

    body = {
        "order_date": "2026-06-01",
        "employee_id": str(emp),
        "to_designation_id": m["officer"],
        "to_post_id": m["second_officer"],
        "to_office_id": str(offices["branch_a"]),
        "promotion_effective_date": "2026-06-01",
    }
    same = await client.post(URL, json=body, headers=maker)
    assert same.status_code == 422 and "more senior" in same.json()["error"]["message"]

    order = (await client.post(URL, json={**body, "to_designation_id": m["so"]}, headers=maker)).json()
    order = (
        await client.post(f"{URL}/{order['id']}/issue", json={"version": order["version"]}, headers=checker)
    ).json()
    assert order["status"] == "issued" and order["to_designation_short_name"] == "SO"
    joined = await client.post(
        f"{URL}/{order['id']}/join",
        json={"version": order["version"], "joined_on": "2026-06-05"},
        headers=maker,
    )
    assert joined.status_code == 200, joined.text
    record = (await client.get(f"/api/v1/employees/{emp}", headers=maker)).json()
    assert record["posting"]["designation_id"] == m["so"]

    far = {
        **body,
        "employee_id": str(emp2),
        "to_designation_id": m["so"],
        "to_office_id": str(offices["branch_b"]),
    }
    order = (await client.post(URL, json=far, headers=maker)).json()
    order = (
        await client.post(f"{URL}/{order['id']}/issue", json={"version": order["version"]}, headers=checker)
    ).json()
    direct = await client.post(
        f"{URL}/{order['id']}/join",
        json={"version": order["version"], "joined_on": "2026-06-05"},
        headers=maker,
    )
    assert direct.status_code == 422 and "release" in direct.json()["error"]["message"]
    order = (
        await client.post(
            f"{URL}/{order['id']}/release",
            json={"version": order["version"], "release_date": "2026-06-03"},
            headers=maker,
        )
    ).json()
    joined = await client.post(
        f"{URL}/{order['id']}/join",
        json={"version": order["version"], "joined_on": "2026-06-05"},
        headers=maker,
    )
    assert joined.status_code == 200, joined.text
