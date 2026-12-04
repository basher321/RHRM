"""b50: transfer order draft -> issue -> release -> join moves the posting (the old row's
effective_to is the joining date); a second open order for the same employee fails; an
issued order can be stayed."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import make_employee
from tests.test_b49_appointments import employed, ids, two_users

URL = "/api/v1/transfer-orders"


async def test_transfer_flow(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B50")
    m = await ids(auth_env)
    emp = await make_employee(auth_env, "B50-1", offices["branch_a"], "B50 Person")
    await employed(auth_env, emp)
    emp2 = await make_employee(auth_env, "B50-2", offices["branch_a"], "B50 Second")
    await employed(auth_env, emp2)
    maker, checker = await two_users(auth_env, "b50", "transfers")
    client = auth_env.client

    body = {
        "order_date": "2026-03-01",
        "employee_id": str(emp),
        "to_office_id": str(offices["branch_b"]),
        "to_post_id": m["second_officer"],
        "reason": "Administrative",
    }
    order = (await client.post(URL, json=body, headers=maker)).json()
    assert order["status"] == "draft" and order["employee_name_en"] == "B50 Person"
    assert order["to_office_name_en"] == "B50 branch_b"

    issued = await client.post(
        f"{URL}/{order['id']}/issue", json={"version": order["version"]}, headers=checker
    )
    assert issued.status_code == 200, issued.text
    order = issued.json()
    assert order["from_office_name_en"] == "B50 branch_a"

    second = (await client.post(URL, json=body, headers=maker)).json()
    twice = await client.post(
        f"{URL}/{second['id']}/issue", json={"version": second["version"]}, headers=checker
    )
    assert twice.status_code in (409, 422), twice.text

    released = await client.post(
        f"{URL}/{order['id']}/release",
        json={"version": order["version"], "release_date": "2026-03-10"},
        headers=maker,
    )
    assert released.status_code == 200, released.text
    order = released.json()
    joined = await client.post(
        f"{URL}/{order['id']}/join",
        json={"version": order["version"], "joined_on": "2026-03-15"},
        headers=maker,
    )
    assert joined.status_code == 200, joined.text
    assert joined.json()["status"] == "joined"

    postings = (await client.get(f"/api/v1/employees/{emp}/postings", headers=maker)).json()
    by_office = {p["office_id"]: p for p in postings}
    assert by_office[str(offices["branch_a"])]["effective_to"] == "2026-03-15"
    assert by_office[str(offices["branch_b"])]["effective_from"] == "2026-03-15"

    stay = (await client.post(URL, json={**body, "employee_id": str(emp2)}, headers=maker)).json()
    stay = (
        await client.post(f"{URL}/{stay['id']}/issue", json={"version": stay["version"]}, headers=checker)
    ).json()
    stayed = await client.post(
        f"{URL}/{stay['id']}/stay",
        json={"version": stay["version"], "reason": "Court order"},
        headers=checker,
    )
    assert stayed.status_code == 200, stayed.text
    assert stayed.json()["status"] == "stayed"
