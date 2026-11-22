"""b43: the type comes from the content - a '.pdf' name with PNG bytes is stored as
image/png, and a PDF is refused as a photo by the kind rule; a text file gives 415;
10 MB + 1 byte gives 413."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers, make_employee
from tests.test_b42_upload_ok import PDF, upload_form

PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 64


async def test_upload_bad(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B43")
    employee = await make_employee(auth_env, "B43-1", offices["branch_a"], "B43 Person")
    headers = await hr_headers(auth_env, "b43_hr", {"employee_records": ("view", "create", "edit")})
    client = auth_env.client
    url = f"/api/v1/employees/{employee}/documents"

    disguised = await client.post(url, **upload_form("scan.pdf", PNG), headers=headers)
    assert disguised.status_code == 201, disguised.text
    assert disguised.json()["mime_type"] == "image/png"

    # Different bytes: one file in the store belongs to one document (storage_key is unique).
    as_photo = await client.post(
        url, **upload_form("photo.png", PNG + b"photo", kind="photo"), headers=headers
    )
    assert as_photo.status_code == 201, as_photo.text
    pdf_photo = await client.post(url, **upload_form("photo.pdf", PDF, kind="photo"), headers=headers)
    assert pdf_photo.status_code == 422 and pdf_photo.json()["error"]["code"] == "wrong_type_for_kind"

    text = await client.post(url, **upload_form("notes.pdf", b"just some text\n"), headers=headers)
    assert text.status_code == 415, text.text
    assert text.json()["error"]["code"] == "unsupported_type"

    too_big = b"%PDF-1.4\n" + b"0" * (10 * 1024 * 1024 + 1 - 9)
    assert len(too_big) == 10 * 1024 * 1024 + 1
    response = await client.post(url, **upload_form("big.pdf", too_big), headers=headers)
    assert response.status_code == 413, response.text
    assert response.json()["error"]["code"] == "file_too_large"

    # The photo can be set from the image document; not from the PDF certificate.
    record_version = (await client.get(f"/api/v1/employees/{employee}", headers=headers)).json()
    assert record_version["photo_document_id"] is None
    photo = await client.put(
        f"/api/v1/employees/{employee}/photo", json={"document_id": as_photo.json()["id"]}, headers=headers
    )
    assert photo.status_code == 200, photo.text
    assert photo.json()["photo_document_id"] == as_photo.json()["id"]
    wrong = await client.put(
        f"/api/v1/employees/{employee}/signature",
        json={"document_id": disguised.json()["id"]},
        headers=headers,
    )
    assert wrong.status_code == 422
