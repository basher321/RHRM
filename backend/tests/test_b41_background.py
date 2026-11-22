"""b41: add education (GPA) and prior experience; an invalid GPA and experience ending
after joining give 422 with the database's messages."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers, make_employee


async def test_background(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B41")
    # make_employee: joined 2015-01-01.
    employee = await make_employee(auth_env, "B41-1", offices["branch_a"], "B41 Person")
    headers = await hr_headers(auth_env, "b41_hr", {"employee_records": ("view", "create", "edit")})
    await as_user(auth_env.conn, auth_env.superadmin_id)
    masters = str(
        await fetch_val(auth_env.conn, "SELECT id FROM hr.exam_levels WHERE level_code = 'masters'")
    )
    client = auth_env.client
    base = f"/api/v1/employees/{employee}"
    education = {
        "exam_level_id": masters,
        "exam_name": "M.Sc. (Agriculture)",
        "institution": "B41 University",
        "passing_year": 2010,
        "result_type": "cgpa",
        "gpa_x100": 350,
        "gpa_scale_x100": 400,
    }

    added = await client.post(f"{base}/education", json=education, headers=headers)
    assert added.status_code == 201, added.text
    assert added.json()["gpa_x100"] == 350 and added.json()["version"]

    bad_gpa = await client.post(
        f"{base}/education",
        json={**education, "exam_name": "B41 bad", "gpa_x100": 550, "gpa_scale_x100": 500},
        headers=headers,
    )
    assert bad_gpa.status_code == 422, bad_gpa.text
    assert bad_gpa.json()["error"]["code"] == "rule_violation"
    assert bad_gpa.json()["error"]["message"]

    experience = {"organisation": "B41 Earlier Bank", "from_date": "2008-01-01", "to_date": "2012-12-31"}
    ok = await client.post(f"{base}/prior-experience", json=experience, headers=headers)
    assert ok.status_code == 201, ok.text

    after_joining = await client.post(
        f"{base}/prior-experience", json={**experience, "to_date": "2015-06-30"}, headers=headers
    )
    assert after_joining.status_code == 422, after_joining.text
    assert after_joining.json()["error"]["code"] == "rule_violation"
    assert "join" in after_joining.json()["error"]["message"].lower()

    listed = await client.get(f"{base}/education", headers=headers)
    assert [row["exam_name"] for row in listed.json()] == ["M.Sc. (Agriculture)"]
    highest = await client.get(f"{base}/highest-education", headers=headers)
    assert highest.status_code == 200 and highest.json()["exam_name"] == "M.Sc. (Agriculture)"

    patched = await client.patch(
        f"/api/v1/employee-education/{added.json()['id']}",
        json={"version": added.json()["version"], "group_subject": "Agronomy"},
        headers=headers,
    )
    assert patched.status_code == 200, patched.text
    assert patched.json()["group_subject"] == "Agronomy"
