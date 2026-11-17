"""b24: create, update and close offices through the API; closing a zone that still has an
active branch gives the database's rule message (422)."""

from datetime import date

from app.db import fetch_val
from tests.conftest import AuthEnv, approval_rules_off, as_user, make_offices, make_role, user_headers

URL = "/api/v1/admin/offices"


async def test_offices(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B24")
    await approval_rules_off(auth_env, "organisation")
    await make_role(auth_env, "b24_org", {"organisation": ("view", "create", "edit")})
    headers = await user_headers(
        auth_env, "b24_admin", "B24-Admin-Pass-2026", (("b24_org", "all_offices", None),)
    )
    client = auth_env.client
    await as_user(auth_env.conn, auth_env.superadmin_id)
    district = str(await fetch_val(auth_env.conn, "SELECT id FROM hr.geo_districts ORDER BY code LIMIT 1"))

    zone = await client.post(
        URL,
        json={
            "office_code": "B24-ZN",
            "name_en": "B24 New Zone",
            "office_level": "zone",
            "parent_id": str(offices["division"]),
            "geo_district_id": district,
        },
        headers=headers,
    )
    assert zone.status_code == 201, zone.text
    zone_id = zone.json()["id"]
    branch = await client.post(
        URL,
        json={
            "office_code": "B24-BR",
            "name_en": "B24 New Branch",
            "office_level": "branch",
            "parent_id": zone_id,
            "geo_district_id": district,
        },
        headers=headers,
    )
    assert branch.status_code == 201, branch.text

    renamed = await client.patch(
        f"{URL}/{zone_id}",
        json={"version": zone.json()["version"], "name_en": "B24 Renamed Zone"},
        headers=headers,
    )
    assert renamed.status_code == 200, renamed.text
    assert renamed.json()["name_en"] == "B24 Renamed Zone"

    # The code never changes.
    code_change = await client.patch(
        f"{URL}/{zone_id}", json={"version": renamed.json()["version"], "office_code": "X"}, headers=headers
    )
    assert code_change.status_code == 422

    today = date.today().isoformat()
    refused = await client.post(
        f"{URL}/{zone_id}/close",
        json={"version": renamed.json()["version"], "closed_on": today},
        headers=headers,
    )
    assert refused.status_code == 422, refused.text
    assert refused.json()["error"]["code"] == "rule_violation"
    assert "active child" in refused.json()["error"]["message"]

    closed_branch = await client.post(
        f"{URL}/{branch.json()['id']}/close",
        json={"version": branch.json()["version"], "closed_on": today},
        headers=headers,
    )
    assert closed_branch.status_code == 200, closed_branch.text
    assert closed_branch.json()["is_active"] is False

    current = await client.get(f"{URL}/{zone_id}", headers=headers)
    assert current.json()["active_child_count"] == 0
    assert current.json()["path"].endswith("B24 Renamed Zone")
    closed_zone = await client.post(
        f"{URL}/{zone_id}/close",
        json={"version": current.json()["version"], "closed_on": today},
        headers=headers,
    )
    assert closed_zone.status_code == 200, closed_zone.text
    assert closed_zone.json()["is_active"] is False

    # Without organisation 'create' the API refuses.
    await make_role(auth_env, "b24_viewer", {"organisation": ("view",)})
    viewer = await user_headers(
        auth_env, "b24_view", "B24-Viewer-Pass-2026", (("b24_viewer", "all_offices", None),)
    )
    denied = await client.post(
        URL, json={"office_code": "B24-NO", "name_en": "No", "office_level": "other"}, headers=viewer
    )
    assert denied.status_code == 403
