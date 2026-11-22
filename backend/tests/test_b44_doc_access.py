"""b44: a user who cannot see the employee gets 404 for the document's content (and its
metadata)."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers, make_employee
from tests.test_b42_upload_ok import PDF, upload_form


async def test_doc_access(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B44")
    employee = await make_employee(auth_env, "B44-1", offices["branch_a"], "B44 Person")
    hr = await hr_headers(auth_env, "b44_hr", {"employee_records": ("view", "create", "edit")})
    zone_b = await hr_headers(
        auth_env,
        "b44_zone_b",
        {"employee_records": ("view", "create", "edit")},
        ("office_tree", offices["zone_b"]),
        home_office_id=offices["zone_b"],
    )
    client = auth_env.client

    uploaded = await client.post(
        f"/api/v1/employees/{employee}/documents", **upload_form("b44.pdf", PDF + b"b44"), headers=hr
    )
    assert uploaded.status_code == 201, uploaded.text
    doc_id = uploaded.json()["id"]

    assert (await client.get(f"/api/v1/documents/{doc_id}/content", headers=hr)).status_code == 200
    hidden = await client.get(f"/api/v1/documents/{doc_id}/content", headers=zone_b)
    assert hidden.status_code == 404, hidden.text
    assert b"%PDF" not in hidden.content
    assert (await client.get(f"/api/v1/documents/{doc_id}", headers=zone_b)).status_code == 404
    assert (await client.get(f"/api/v1/employees/{employee}", headers=zone_b)).status_code == 404
    # Nor can they upload for that employee.
    refused = await client.post(
        f"/api/v1/employees/{employee}/documents", **upload_form("x.pdf", PDF + b"x"), headers=zone_b
    )
    assert refused.status_code == 404
