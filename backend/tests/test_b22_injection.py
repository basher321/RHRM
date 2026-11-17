"""b22: hostile filter, keyword and sort values are harmless - they are bound parameters
or refused with 422 - and hr.offices still exists afterwards."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices, make_role, user_headers

URL = "/api/v1/admin/offices"
HOSTILE = (
    "x'; drop table hr.offices; --",
    'x"; DROP TABLE hr.offices --',
    "%' OR '1'='1",
    "*' OR 1=1 --",
    "x\\'; select pg_sleep(5); --",
)


async def test_injection_is_harmless(auth_env: AuthEnv) -> None:
    await make_offices(auth_env, "B22")
    await make_role(auth_env, "b22_viewer_role", {"organisation": ("view",)})
    headers = await user_headers(
        auth_env, "b22_viewer", "B22-Viewer-Pass-2026", (("b22_viewer_role", "all_offices", None),)
    )
    client = auth_env.client

    for value in HOSTILE:
        # Text values are parameters: they simply match nothing.
        for params in (
            {"q": value},
            {"f.name.eq": value},
            {"f.code.in": value},
            {"f.name.like": value},
            {"f.code.contains": value},
        ):
            response = await client.get(URL, params=params, headers=headers)
            assert response.status_code == 200, (params, response.text)
            assert response.json()["total"] == 0, params

        # Typed values, field names, operators and sort keys are checked: 422, never SQL.
        for params in (
            {"f.opened_on.eq": value},
            {"f.parent.eq": value},
            {"f.active.eq": value},
            {f"f.{value}.eq": "1"},
            {f"f.code.{value}": "1"},
            {"sort": value},
            {"page_size": value},
        ):
            response = await client.get(URL, params=params, headers=headers)
            assert response.status_code == 422, (params, response.text)
            assert response.json()["error"]["code"] == "invalid_filter"

    await as_user(auth_env.conn, auth_env.superadmin_id)
    assert await fetch_val(auth_env.conn, "SELECT to_regclass('hr.offices') IS NOT NULL")
    count = await fetch_val(auth_env.conn, "SELECT count(*) FROM hr.offices WHERE office_code LIKE 'B22-%'")
    assert count >= 5  # make_offices adds 5 (6 when it also had to create a head office)
