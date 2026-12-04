"""b167: the company profile is readable without signing in (no storage keys); an admin
edits it with its version; a user without system_parameters edit gets 403; a stale
version gets 409."""

from tests.conftest import SUPER_ADMIN, AuthEnv, user_headers
from tests.test_b35_list_search import hr_headers

PASSWORD = "Company-Test-Pass-2026"
PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 64


async def test_company_profile(auth_env: AuthEnv) -> None:
    client = auth_env.client
    r = await client.get("/api/v1/public/company")
    assert r.status_code == 200, r.text
    public = r.json()
    assert public["name_en"] and public["short_name"]
    assert not any("storage" in k for k in public)

    admin = await user_headers(auth_env, "b167_admin", PASSWORD, SUPER_ADMIN)
    viewer = await hr_headers(auth_env, "b167_viewer", {"system_parameters": ("view",)})

    r = await client.get("/api/v1/admin/company", headers=viewer)
    assert r.status_code == 200, r.text
    profile = r.json()
    assert "logo_storage_key" not in profile and profile["version"]

    r = await client.patch(
        "/api/v1/admin/company", json={"version": profile["version"], "dept_line": "x"}, headers=viewer
    )
    assert r.status_code == 403

    r = await client.patch(
        "/api/v1/admin/company",
        json={"version": profile["version"], "dept_line": "B167 Division", "watermark": False},
        headers=admin,
    )
    assert r.status_code == 200, r.text
    assert r.json()["dept_line"] == "B167 Division" and r.json()["watermark"] is False

    r = await client.patch(
        "/api/v1/admin/company", json={"version": profile["version"], "dept_line": "stale"}, headers=admin
    )
    assert r.status_code == 409, r.text

    r = await client.get("/api/v1/public/company")
    assert r.json()["dept_line"] == "B167 Division"

    r = await client.patch("/api/v1/admin/company", json={"version": "x", "name_en": ""}, headers=admin)
    assert r.status_code == 422
