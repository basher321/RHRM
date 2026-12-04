"""b164 (spec 901, GAP-01): the nominees list can be filtered by employee (Employee Profile
'Nominees' tab) and carries the scheme name."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers
from tests.test_b73_device_push import staff

URL = "/api/v1/registers"


async def test_nominees_by_employee(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B164")
    one = await staff(auth_env, "B164-1", offices["branch_a"], "B164 First")
    two = await staff(auth_env, "B164-2", offices["branch_a"], "B164 Second")
    hr = await hr_headers(
        auth_env, "b164_hr", {"nominees": ("view", "create", "edit"), "employee_records": ("view",)}
    )
    client = auth_env.client
    schemes = (await client.get("/api/v1/lookups/nominee_schemes", headers=hr)).json()
    scheme = schemes[0]

    # Design form (one row per nominee): the draft declaration is made on the first save.
    for employee, name, relation in ((one, "Nominee One", "son"), (two, "Nominee Two", "Nephew")):
        added = await client.post(
            f"{URL}/nom.nom",
            json={
                "employee_id": str(employee),
                "scheme_id": scheme["id"],
                "name_en": name,
                "relation_text": relation,
                "age_years": 11,
                "share_bps": 10000,
            },
            headers=hr,
        )
        assert added.status_code == 201, added.text
        row = added.json()
        assert row["status"] == "draft" and row["age"] == 11
        assert row["relation_text"] == ("Son" if relation == "son" else "Nephew")

    listed = await client.get(f"{URL}/nom.nom.nominees", params={"f.employee.eq": str(one)}, headers=hr)
    assert listed.status_code == 200, listed.text
    items = listed.json()["items"]
    assert [i["name_en"] for i in items] == ["Nominee One"]
    assert items[0]["scheme_name_en"] == scheme["name_en"] and items[0]["employee_id"] == str(one)
