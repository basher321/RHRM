"""b48: an employee_self_service user gets /me/employee and their own documents, gets 404
for another employee (record and document), and cannot PATCH their own record."""

from tests.conftest import SELF_SERVICE, AuthEnv, as_user, make_offices, user_headers
from tests.test_b35_list_search import PASSWORD, hr_headers, make_employee
from tests.test_b42_upload_ok import PDF, upload_form


async def test_self_service(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B48")
    own = await make_employee(auth_env, "B48-1", offices["branch_a"], "B48 Self")
    other = await make_employee(auth_env, "B48-2", offices["branch_a"], "B48 Other")
    hr = await hr_headers(auth_env, "b48_hr", {"employee_records": ("view", "create", "edit")})
    me = await user_headers(auth_env, "b48_self", PASSWORD, SELF_SERVICE, home_office_id=offices["branch_a"])
    unlinked = await user_headers(auth_env, "b48_unlinked", PASSWORD, SELF_SERVICE)
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "UPDATE hr.app_users SET employee_id = %s WHERE username = 'b48_self'", (own,)
    )
    client = auth_env.client

    own_doc = await client.post(
        f"/api/v1/employees/{own}/documents", **upload_form("own.pdf", PDF + b"own"), headers=hr
    )
    other_doc = await client.post(
        f"/api/v1/employees/{other}/documents", **upload_form("other.pdf", PDF + b"other"), headers=hr
    )
    assert own_doc.status_code == 201 and other_doc.status_code == 201

    record = await client.get("/api/v1/me/employee", headers=me)
    assert record.status_code == 200, record.text
    assert record.json()["employee_no"] == "B48-1" and "field_meta" in record.json()

    documents = await client.get("/api/v1/me/employee/documents", headers=me)
    assert [d["id"] for d in documents.json()["items"]] == [own_doc.json()["id"]]
    own_content = await client.get(f"/api/v1/documents/{own_doc.json()['id']}/content", headers=me)
    assert own_content.status_code == 200
    assert (await client.get("/api/v1/me/employee/education", headers=me)).status_code == 200
    assert (await client.get("/api/v1/me/employee/service-book", headers=me)).status_code == 200

    assert (await client.get(f"/api/v1/employees/{other}", headers=me)).status_code in (403, 404)
    other_content = await client.get(f"/api/v1/documents/{other_doc.json()['id']}/content", headers=me)
    assert other_content.status_code == 404

    version = record.json()["version"]
    patched = await client.patch(
        f"/api/v1/employees/{own}", json={"version": version, "mobile": "1"}, headers=me
    )
    assert patched.status_code == 403

    none = await client.get("/api/v1/me/employee", headers=unlinked)
    assert none.status_code == 404 and none.json()["error"]["code"] == "no_linked_employee"
