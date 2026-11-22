"""b40: a name change and an address change close the old rows the day before.

History rows use '[)' ranges (CLAUDE.md): the old row gets effective_to = the new start,
so its last day is the day before."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers, make_employee


async def test_dated_changes(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B40")
    employee = await make_employee(auth_env, "B40-1", offices["branch_a"], "B40 Old Name")
    headers = await hr_headers(auth_env, "b40_hr", {"employee_records": ("view", "create", "edit")})
    client = auth_env.client
    base = f"/api/v1/employees/{employee}"

    names = await client.post(
        f"{base}/name-changes",
        json={"effective_from": "2024-03-01", "name_en": "B40 New Name", "change_reason": "Gazette"},
        headers=headers,
    )
    assert names.status_code == 201, names.text
    rows = names.json()  # newest first
    assert rows[0]["name_en"] == "B40 New Name" and rows[0]["effective_from"] == "2024-03-01"
    assert rows[0]["effective_to"] is None and rows[0]["father_name_en"] == "Test Father"
    assert rows[1]["name_en"] == "B40 Old Name" and rows[1]["effective_to"] == "2024-03-01"

    same_day = await client.post(
        f"{base}/name-changes", json={"effective_from": "2024-03-01", "name_en": "Again"}, headers=headers
    )
    assert same_day.status_code == 422 and same_day.json()["error"]["code"] == "rule_violation"

    addresses = await client.post(
        f"{base}/address-changes",
        json={"kind": "mailing", "effective_from": "2024-06-01", "line_en": "B40 New Road"},
        headers=headers,
    )
    assert addresses.status_code == 201, addresses.text
    mailing = [a for a in addresses.json() if a["address_kind"] == "mailing"]
    assert mailing[0]["line_en"] == "B40 New Road" and mailing[0]["effective_from"] == "2024-06-01"
    assert mailing[1]["effective_to"] == "2024-06-01"
    assert [a["effective_to"] for a in addresses.json() if a["address_kind"] == "permanent"] == [None]

    record = (await client.get(base, headers=headers)).json()
    assert record["name"]["name_en"] == "B40 New Name"
    assert record["addresses"]["mailing"]["line_en"] == "B40 New Road"
