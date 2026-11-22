"""b36: a zone user lists only the employees of the zone (and its branches)."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers, make_employee

URL = "/api/v1/employees"


async def test_list_scope(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B36")
    await make_employee(auth_env, "B36-A1", offices["branch_a"], "B36 Zone A Branch")
    await make_employee(auth_env, "B36-A2", offices["zone_a"], "B36 Zone A Office", post_code="field_officer")
    await make_employee(auth_env, "B36-B1", offices["branch_b"], "B36 Zone B Branch")
    zone_user = await hr_headers(
        auth_env,
        "b36_zone",
        {"employee_records": ("view",)},
        ("office_tree", offices["zone_a"]),
        home_office_id=offices["zone_a"],
    )
    client = auth_env.client

    response = await client.get(URL, params={"q": "B36-*", "sort": "employee_no"}, headers=zone_user)
    assert response.status_code == 200, response.text
    assert [i["employee_no"] for i in response.json()["items"]] == ["B36-A1", "B36-A2"]
    assert response.json()["total"] == 2

    # Asking for zone B explicitly changes nothing.
    other = await client.get(URL, params={"f.office_tree.eq": str(offices["zone_b"])}, headers=zone_user)
    assert other.status_code == 200 and other.json()["total"] == 0
