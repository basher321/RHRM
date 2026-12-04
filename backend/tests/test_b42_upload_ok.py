"""b42: a small PDF uploads; the same bytes uploaded again are stored once (same
storage_key, same document); the download has the right headers and bytes. A 5 MB
upload in under 2 s.

Needs RAKUB_FILE_STORE_DIR (a folder outside the project) in the environment."""

import time
from pathlib import Path

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers, make_employee

PDF = b"%PDF-1.4\n1 0 obj << /Type /Catalog >> endobj\ntrailer << /Root 1 0 R >>\n%%EOF\n"


def upload_form(name: str, data: bytes, kind: str = "certificate", title: str = "Test document") -> dict:
    return {
        "files": {"file": (name, data, "application/octet-stream")},
        "data": {"doc_kind": kind, "title": title},
    }


async def test_upload_ok(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B42")
    employee = await make_employee(auth_env, "B42-1", offices["branch_a"], "B42 Person")
    headers = await hr_headers(auth_env, "b42_hr", {"employee_records": ("view", "create", "edit")})
    client = auth_env.client
    url = f"/api/v1/employees/{employee}/documents"
    root: Path = auth_env.app.state.file_store

    first = await client.post(url, **upload_form("../Appointment letter (2015).pdf", PDF), headers=headers)
    assert first.status_code == 201, first.text
    doc = first.json()
    assert doc["mime_type"] == "application/pdf" and doc["size_bytes"] == len(PDF)
    assert doc["file_name"] == "Appointment letter (2015).pdf"
    assert "storage_key" not in doc

    again = await client.post(url, **upload_form("copy.pdf", PDF), headers=headers)
    assert again.status_code == 200, again.text
    assert again.json()["id"] == doc["id"]

    await as_user(auth_env.conn, auth_env.superadmin_id)
    key = await fetch_val(auth_env.conn, "SELECT storage_key FROM hr.documents WHERE id = %s", (doc["id"],))
    assert key == f"{doc['sha256'][:2]}/{doc['sha256'][2:4]}/{doc['sha256']}"
    assert (
        await fetch_val(
            auth_env.conn, "SELECT count(*) FROM hr.documents WHERE sha256 = %s", (doc["sha256"],)
        )
        == 1
    )
    assert (root / key).read_bytes() == PDF
    assert not list(root.glob(".upload-*"))  # no temporary file left behind

    content = await client.get(f"/api/v1/documents/{doc['id']}/content", headers=headers)
    assert content.status_code == 200
    assert content.content == PDF
    assert content.headers["content-type"].startswith("application/pdf")
    assert content.headers["content-disposition"].startswith("attachment;")
    assert "Appointment" in content.headers["content-disposition"]
    assert content.headers["x-content-type-options"] == "nosniff"
    assert content.headers["cache-control"] == "no-store"

    listed = await client.get(url, headers=headers)
    assert listed.json()["total"] == 1

    # Non-functional rule: a 5 MB upload in under 2 seconds.
    big = b"%PDF-1.4\n" + b"0" * (5 * 1024 * 1024)
    started = time.perf_counter()
    response = await client.post(url, **upload_form("big.pdf", big, kind="other"), headers=headers)
    elapsed = time.perf_counter() - started
    assert response.status_code == 201, response.text
    assert elapsed < 2, f"5 MB upload took {elapsed:.2f} s"
