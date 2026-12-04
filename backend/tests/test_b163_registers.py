"""b163 (spec 35): the generic register API lists, creates, edits and runs status actions
through the database rules; unknown registers, fields and actions are refused; the
resource permission is checked; every register's list answers."""

from app.services.register_defs import REGISTERS
from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers
from tests.test_b73_device_push import staff

URL = "/api/v1/registers"


async def test_register_flow(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B163")
    employee = await staff(auth_env, "B163-1", offices["branch_a"], "B163 Achiever")
    grants = {"rewards": ("view", "create", "edit", "approve"), "employee_records": ("view",)}
    maker = await hr_headers(auth_env, "b163_maker", grants)
    checker = await hr_headers(auth_env, "b163_checker", grants)
    viewer = await hr_headers(auth_env, "b163_viewer", {"employee_records": ("view",)})
    client = auth_env.client

    body = {
        "employee_id": str(employee),
        "subject": "Best recovery of the year",
        "achievement_date": "2026-06-30",
        "office_id": str(offices["branch_a"]),
        "reward_amount_poisha": 500000,
    }
    created = await client.post(f"{URL}/ach.r", json=body, headers=maker)
    assert created.status_code == 201, created.text
    row = created.json()
    assert row["achievement_kind"] == "reward" and row["status"] == "draft"
    assert row["employee_name_en"] == "B163 Achiever" and row["version"]

    listed = await client.get(f"{URL}/ach.r", params={"q": "B163"}, headers=maker)
    assert listed.status_code == 200 and listed.json()["total"] == 1
    # The other kind's screen does not show it.
    assert (await client.get(f"{URL}/ach.a", params={"q": "B163"}, headers=maker)).json()["total"] == 0

    edited = await client.patch(
        f"{URL}/ach.r/{row['id']}",
        json={"version": row["version"], "subject": "Best recovery 2026"},
        headers=maker,
    )
    assert edited.status_code == 200, edited.text
    assert edited.json()["subject"] == "Best recovery 2026"

    not_allowed = await client.patch(
        f"{URL}/ach.r/{row['id']}",
        json={"version": edited.json()["version"], "status": "issued"},
        headers=maker,
    )
    assert not_allowed.status_code == 422 and "status" in not_allowed.json()["error"]["message"]

    issued = await client.post(
        f"{URL}/ach.r/{row['id']}/issue", json={"version": edited.json()["version"]}, headers=checker
    )
    assert issued.status_code == 200, issued.text
    assert issued.json()["status"] == "issued"

    one = await client.get(f"{URL}/ach.r/{row['id']}", headers=maker)
    assert one.status_code == 200 and one.json()["status"] == "issued"

    assert (await client.get(f"{URL}/no.such", headers=maker)).status_code == 404
    assert (await client.post(f"{URL}/ach.r/{row['id']}/explode", json={}, headers=maker)).status_code == 404
    assert (await client.get(f"{URL}/ach.r", headers=viewer)).status_code == 403
    missing = await client.post(f"{URL}/ach.r", json={"employee_id": str(employee)}, headers=maker)
    assert missing.status_code == 422
    nested = await client.post(f"{URL}/ach.r", json={**body, "subject": {"x": 1}}, headers=maker)
    assert nested.status_code == 422
    read_only = await client.post(
        f"{URL}/promo.vac", json={"office_id": str(offices["branch_a"])}, headers=maker
    )
    assert read_only.status_code in (403, 405)


async def test_every_register_lists(auth_env: AuthEnv) -> None:
    every = {code: ("view",) for code in {r.resource for r in REGISTERS.values()}}
    admin = await hr_headers(auth_env, "b163_all", {**every, "employee_records": ("view",)})
    for key in REGISTERS:
        response = await auth_env.client.get(f"{URL}/{key}", params={"page_size": 5}, headers=admin)
        assert response.status_code == 200, f"{key}: {response.text}"
        assert "items" in response.json() and "total" in response.json()
