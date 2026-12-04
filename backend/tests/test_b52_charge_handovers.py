"""b52: a handover to the same person fails; complete sets completed_at; the list shows
both names; cancel keeps the reason in remarks."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import make_employee
from tests.test_b49_appointments import ids, two_users

URL = "/api/v1/charge-handovers"


async def test_handover_flow(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B52")
    m = await ids(auth_env)
    a = await make_employee(auth_env, "B52-1", offices["branch_a"], "B52 Giver")
    b = await make_employee(auth_env, "B52-2", offices["branch_a"], "B52 Taker")
    maker, _ = await two_users(auth_env, "b52", "service_events")
    client = auth_env.client

    body = {
        "office_id": str(offices["branch_a"]),
        "post_id": m["manager"],
        "handed_over_by": str(a),
        "taken_over_by": str(a),
        "handover_date": "2026-04-01",
    }
    same = await client.post(URL, json=body, headers=maker)
    assert same.status_code == 422, same.text

    row = (await client.post(URL, json={**body, "taken_over_by": str(b)}, headers=maker)).json()
    assert row["handed_over_by_name_en"] == "B52 Giver" and row["taken_over_by_name_en"] == "B52 Taker"
    done = await client.post(f"{URL}/{row['id']}/complete", json={"version": row["version"]}, headers=maker)
    assert done.status_code == 200, done.text
    assert done.json()["status"] == "completed" and done.json()["completed_at"]

    listed = (await client.get(URL, params={"q": "B52 Taker"}, headers=maker)).json()
    assert listed["total"] == 1

    other = (await client.post(URL, json={**body, "taken_over_by": str(b)}, headers=maker)).json()
    cancelled = await client.post(
        f"{URL}/{other['id']}/cancel",
        json={"version": other["version"], "reason": "Wrong date"},
        headers=maker,
    )
    assert cancelled.status_code == 200 and cancelled.json()["remarks"] == "Cancelled: Wrong date"
