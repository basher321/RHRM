"""b23: two PATCHes with the same version - the first succeeds, the second gets 409
'stale_version' with the current version.

A seeded designation is used: all requests of a backend test share one transaction, so
now() (and so updated_at) is the same for every change made inside the test; a row
created in the test would keep the same version after an update. A seeded row's
updated_at is older, so the first PATCH changes it."""

from tests.conftest import AuthEnv, make_role, user_headers

URL = "/api/v1/admin/masters/designations"


async def test_stale_version(auth_env: AuthEnv) -> None:
    await make_role(auth_env, "b23_masters", {"masters": ("view", "edit")})
    headers = await user_headers(
        auth_env, "b23_editor", "B23-Editor-Pass-2026", (("b23_masters", "all_offices", None),)
    )
    client = auth_env.client

    listed = await client.get(URL, params={"f.code.eq": "spo"}, headers=headers)
    assert listed.status_code == 200, listed.text
    item = listed.json()["items"][0]
    first_version = item["version"]

    first = await client.patch(
        f"{URL}/{item['id']}", json={"version": first_version, "short_name": "SPO-B23"}, headers=headers
    )
    assert first.status_code == 200, first.text
    new_version = first.json()["version"]
    assert new_version != first_version
    assert first.json()["short_name"] == "SPO-B23"

    second = await client.patch(
        f"{URL}/{item['id']}", json={"version": first_version, "short_name": "SPO-LOST"}, headers=headers
    )
    assert second.status_code == 409, second.text
    error = second.json()["error"]
    assert error["code"] == "stale_version"
    assert error["detail"]["current_version"] == new_version

    current = await client.get(f"{URL}/{item['id']}", headers=headers)
    assert current.json()["short_name"] == "SPO-B23"

    # A version without a time zone, or that is not a date, is refused.
    bad = await client.patch(
        f"{URL}/{item['id']}", json={"version": "yesterday", "name_bn": None}, headers=headers
    )
    assert bad.status_code == 422
