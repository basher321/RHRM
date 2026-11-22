"""b37: the full record includes field_meta and version; a branch_manager (nid_enc hidden
for that role by the seed) does not get nid_last4. GET /employees/{id} under 300 ms."""

import time

from tests.conftest import AuthEnv, make_offices, user_headers
from tests.test_b35_list_search import PASSWORD, hr_headers, make_employee


async def test_record_meta(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B37")
    employee = await make_employee(auth_env, "B37-1", offices["branch_a"], "B37 Person")
    hr = await hr_headers(auth_env, "b37_hr", {"employee_records": ("view", "edit")})
    manager = await user_headers(
        auth_env,
        "b37_manager",
        PASSWORD,
        (("branch_manager", "own_office", offices["branch_a"]),),
        home_office_id=offices["branch_a"],
    )
    client = auth_env.client
    url = f"/api/v1/employees/{employee}"

    await client.get(url, headers=hr)  # warm up
    started = time.perf_counter()
    full = await client.get(url, headers=hr)
    elapsed_ms = (time.perf_counter() - started) * 1000
    assert full.status_code == 200, full.text
    body = full.json()
    assert elapsed_ms < 300, f"record took {elapsed_ms:.0f} ms"
    assert body["employee_no"] == "B37-1" and body["version"]
    assert "nid_last4" in body and "nid_enc" not in body and "etin_enc" not in body
    assert body["field_meta"]["mobile"] == {"access": "edit", "required": False}
    assert body["field_meta"]["nid_last4"]["access"] == "edit"
    assert body["name"]["name_en"] == "B37 Person"
    assert set(body["addresses"]) == {"permanent", "mailing"}
    assert body["posting"]["office_id"] == str(offices["branch_a"])
    assert body["prl_start_date"] and body["retirement_date"]

    limited = await client.get(url, headers=manager)
    assert limited.status_code == 200, limited.text
    assert "nid_last4" not in limited.json()
    assert limited.json()["field_meta"]["nid_last4"]["access"] == "hidden"
    assert limited.json()["field_meta"]["mobile"]["access"] == "read"  # view only

    # nid_last4 is not searchable or filterable for them either.
    search = await client.get("/api/v1/employees", params={"f.nid_last4.eq": "1234"}, headers=manager)
    assert search.status_code == 422
