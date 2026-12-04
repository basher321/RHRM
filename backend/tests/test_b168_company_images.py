"""b168: logo upload (PNG ok, text 415, too big 413) and removal; a signature with slots
(bad slot 422); a seal is deactivated, not deleted; images are served to signed-in users
only. Needs RAKUB_FILE_STORE_DIR."""

import json

from tests.conftest import SUPER_ADMIN, AuthEnv, user_headers
from tests.test_b35_list_search import hr_headers
from tests.test_b167_company_profile import PASSWORD, PNG

BASE = "/api/v1/admin/company"


async def test_company_images(auth_env: AuthEnv) -> None:
    client = auth_env.client
    admin = await user_headers(auth_env, "b168_admin", PASSWORD, SUPER_ADMIN)
    anyone = await hr_headers(auth_env, "b168_any", {"employee_records": ("view",)})

    r = await client.post(
        f"{BASE}/logo", files={"file": ("logo.txt", b"plain text", "text/plain")}, headers=admin
    )
    assert r.status_code == 415, r.text
    r = await client.post(
        f"{BASE}/logo", files={"file": ("big.png", PNG + b"\x00" * 4_000_001, "image/png")}, headers=admin
    )
    assert r.status_code == 413, r.text
    r = await client.post(f"{BASE}/logo", files={"file": ("logo.png", PNG, "image/png")}, headers=admin)
    assert r.status_code == 200, r.text
    assert r.json()["has_logo"] is True

    r = await client.get("/api/v1/public/company/logo")
    assert r.status_code == 200 and r.content == PNG and r.headers["content-type"] == "image/png"
    assert (await client.get("/api/v1/public/company")).json()["has_logo"] is True

    r = await client.post(f"{BASE}/logo/remove", headers=admin)
    assert r.status_code == 200 and r.json()["has_logo"] is False
    assert (await client.get("/api/v1/public/company/logo")).status_code == 404

    form = {"position_en": "Manager", "person_name": "B168 Signer", "slots": json.dumps(["Somewhere"])}
    r = await client.post(
        f"{BASE}/signatures", data=form, files={"file": ("s.png", PNG, "image/png")}, headers=admin
    )
    assert r.status_code == 422, r.text
    form["slots"] = json.dumps(["Prepared by", "Approved by"])
    r = await client.post(
        f"{BASE}/signatures", data=form, files={"file": ("s.png", PNG, "image/png")}, headers=admin
    )
    assert r.status_code == 201, r.text
    signature = r.json()
    assert signature["slots"] == ["Prepared by", "Approved by"] and "storage_key" not in signature

    r = await client.patch(
        f"{BASE}/signatures/{signature['id']}",
        json={"version": signature["version"], "slots": ["Authorized signatory"]},
        headers=admin,
    )
    assert r.status_code == 200 and r.json()["slots"] == ["Authorized signatory"], r.text

    r = await client.post(
        f"{BASE}/seals",
        data={"name_en": "B168 Seal", "categories": json.dumps(["Letter", "Report"])},
        files={"file": ("seal.png", PNG, "image/png")},
        headers=admin,
    )
    assert r.status_code == 201, r.text
    seal = r.json()

    r = await client.get(f"/api/v1/company/images/seal/{seal['id']}", headers=anyone)
    assert r.status_code == 200 and r.content == PNG
    r = await client.get(f"/api/v1/company/images/seal/{seal['id']}")
    assert r.status_code == 401

    r = await client.post(
        f"{BASE}/seals/{seal['id']}/deactivate", json={"version": seal["version"]}, headers=admin
    )
    assert r.status_code == 200 and r.json()["is_active"] is False, r.text
    r = await client.get(f"{BASE}/seals", headers=admin)
    assert seal["id"] not in {s["id"] for s in r.json()}

    r = await client.post(f"{BASE}/logo", files={"file": ("logo.png", PNG, "image/png")}, headers=anyone)
    assert r.status_code == 403
