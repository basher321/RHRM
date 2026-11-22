"""b38: create an employee with the name and two addresses in one call; a missing
required field gives 422 required_field; a date of birth after joining gives the
database's message."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers

URL = "/api/v1/employees"


async def test_create(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B38")
    headers = await hr_headers(auth_env, "b38_hr", {"employee_records": ("view", "create", "edit")})
    client = auth_env.client
    await as_user(auth_env.conn, auth_env.superadmin_id)
    district = str(await fetch_val(auth_env.conn, "SELECT id FROM hr.geo_districts ORDER BY code LIMIT 1"))
    body = {
        "employee_no": "B38-1",
        "file_post_code": "3801",
        "date_of_birth": "1990-05-10",
        "dob_source": "ssc",
        "gender": "female",
        "joining_date": "2016-02-01",
        "appointed_office_id": str(offices["branch_a"]),
        "languages": ["Bangla", "English"],
        "name": {
            "name_en": "B38 Person",
            "name_bn": "বি৩৮ ব্যক্তি",
            "father_name_en": "B38 Father",
            "mother_name_en": "B38 Mother",
        },
        "permanent_address": {"line_en": "Village B38", "geo_district_id": district},
        "mailing_address": {"line_en": "House 38, Road 3", "post_code": "6000", "geo_district_id": district},
    }

    # The role requires mobile: a body without it is refused.
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "INSERT INTO hr.field_rules (role_id, resource_id, field_name, access, is_required)"
        " SELECT r.id, res.id, 'mobile', 'edit', true FROM hr.roles r, hr.resources res"
        " WHERE r.role_code = 'b38_hr_role' AND res.resource_code = 'employee_records'"
    )
    missing = await client.post(URL, json=body, headers=headers)
    assert missing.status_code == 422, missing.text
    assert missing.json()["error"]["code"] == "required_field"
    assert missing.json()["error"]["detail"]["fields"] == ["mobile"]

    created = await client.post(URL, json={**body, "mobile": "01700000038"}, headers=headers)
    assert created.status_code == 201, created.text
    record = created.json()
    assert record["employee_no"] == "B38-1" and record["mobile"] == "01700000038"
    assert record["name"]["name_bn"] == "বি৩৮ ব্যক্তি"
    assert record["addresses"]["mailing"]["post_code"] == "6000"
    assert record["addresses"]["permanent"]["line_en"] == "Village B38"
    assert record["personal_file_no"].startswith("1990-2016-3801-")
    assert record["field_meta"]["mobile"]["required"] is True

    # Postings are not accepted here.
    with_posting = await client.post(
        URL,
        json={**body, "employee_no": "B38-2", "mobile": "1", "current_office_id": str(offices["branch_a"])},
        headers=headers,
    )
    assert with_posting.status_code == 422

    late_birth = await client.post(
        URL,
        json={**body, "employee_no": "B38-3", "mobile": "1", "date_of_birth": "2017-01-01"},
        headers=headers,
    )
    assert late_birth.status_code == 422, late_birth.text
    assert late_birth.json()["error"]["code"] == "rule_violation"
    assert "check constraint" in late_birth.json()["error"]["message"]
