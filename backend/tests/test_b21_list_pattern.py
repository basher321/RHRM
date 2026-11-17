"""b21: the shared list pattern - paging, sorting, keyword with wildcards, eq / between /
in / is_null filters and match=any work; an unknown field, operator or sort gives 422
'invalid_filter'. Also: a 25-row page with 5,000 rows behind it in under 300 ms."""

import time
from datetime import date

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices, make_role, user_headers

URL = "/api/v1/admin/offices"
PASSWORD = "B21-Viewer-Pass-2026"


async def _viewer(env: AuthEnv, username: str) -> dict[str, str]:
    await make_role(env, f"{username}_role", {"organisation": ("view",)})
    return await user_headers(env, username, PASSWORD, ((f"{username}_role", "all_offices", None),))


async def test_list_pattern(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B21")
    conn = auth_env.conn
    await as_user(conn, auth_env.superadmin_id)
    # B21-X01 .. B21-X12 under zone A; opened on the 1st of month n of 2019, NULL every 3rd.
    for n in range(1, 13):
        await conn.execute(
            "INSERT INTO hr.offices"
            " (office_code, name_en, office_level, parent_id, geo_district_id, opened_on)"
            " SELECT %s, %s, 'branch', id, geo_district_id, %s FROM hr.offices WHERE id = %s",
            (
                f"B21-X{n:02d}",
                f"B21 Extra {n:02d}",
                None if n % 3 == 0 else date(2019, n, 1),
                offices["zone_a"],
            ),
        )
    headers = await _viewer(auth_env, "b21_viewer")
    client = auth_env.client

    async def get(params: list[tuple[str, str]] | dict[str, str]) -> dict:
        response = await client.get(URL, params=params, headers=headers)
        assert response.status_code == 200, response.text
        return response.json()

    def codes(body: dict) -> list[str]:
        return [item["office_code"] for item in body["items"]]

    # Paging and sorting.
    page = await get({"q": "B21-X*", "page": "2", "page_size": "5", "sort": "code"})
    assert page["total"] == 12 and page["page"] == 2 and page["page_size"] == 5 and page["has_more"]
    assert codes(page) == [f"B21-X{n:02d}" for n in range(6, 11)]
    assert all("version" in item for item in page["items"])
    last = await get({"q": "B21-X*", "page": "3", "page_size": "5", "sort": "code"})
    assert codes(last) == ["B21-X11", "B21-X12"] and not last["has_more"]
    newest = await get({"q": "B21-X*", "page_size": "3", "sort": "-code"})
    assert codes(newest) == ["B21-X12", "B21-X11", "B21-X10"]

    # Keyword: '?' is one character, no wildcard means "contains".
    assert (await get({"q": "B21-X0?"}))["total"] == 9
    assert (await get({"q": "extra 1"}))["total"] == 3  # B21 Extra 10, 11, 12

    # Filters.
    assert codes(await get({"f.code.eq": "B21-X05"})) == ["B21-X05"]
    between = await get({"q": "B21-X*", "f.opened_on.between": "2019-03-01,2019-06-30", "sort": "code"})
    assert codes(between) == ["B21-X04", "B21-X05"]  # 3 and 6 have no opening date
    assert (await get({"f.code.in": "B21-X01,B21-X02,B21-NONE"}))["total"] == 2
    assert (await get({"q": "B21-X*", "f.opened_on.is_null": ""}))["total"] == 4
    assert (await get({"q": "B21-X*", "f.opened_on.not_null": ""}))["total"] == 8
    assert (await get({"f.code.starts_with": "B21-X1"}))["total"] == 3
    assert (await get({"f.level.eq": "zone", "f.parent.eq": str(offices["division"])}))["total"] == 2
    any_of = await get([("f.code.eq", "B21-X01"), ("f.code.eq", "B21-X02"), ("match", "any")])
    assert sorted(codes(any_of)) == ["B21-X01", "B21-X02"]
    assert (await get([("f.code.eq", "B21-X01"), ("f.code.eq", "B21-X02")]))["total"] == 0

    # Anything outside the allow-list -> 422 naming the field or operator.
    for params, detail_key, detail_value in (
        ({"f.nope.eq": "1"}, "field", "nope"),
        ({"f.code.between_ish": "a,b"}, "op", "between_ish"),
        ({"f.active.like": "t*"}, "op", "like"),
        ({"f.opened_on.eq": "not-a-date"}, "field", "opened_on"),
        ({"f.opened_on.between": "2019-01-01"}, "field", "opened_on"),
        ({"sort": "address_line"}, "field", "address_line"),
    ):
        response = await client.get(URL, params=params, headers=headers)
        assert response.status_code == 422, (params, response.text)
        error = response.json()["error"]
        assert error["code"] == "invalid_filter"
        assert error["detail"][detail_key] == detail_value
    assert (await client.get(URL, params={"page_size": "201"}, headers=headers)).status_code == 422
    assert (await client.get(URL, params={"match": "some"}, headers=headers)).status_code == 422


async def test_list_speed(auth_env: AuthEnv) -> None:
    """Non-functional rule: a 25-row page with 5,000 rows behind it in under 300 ms."""
    offices = await make_offices(auth_env, "B21P")
    conn = auth_env.conn
    await as_user(conn, auth_env.superadmin_id)
    district = await fetch_val(
        conn, "SELECT geo_district_id FROM hr.offices WHERE id = %s", (offices["zone_a"],)
    )
    await conn.execute(
        "INSERT INTO hr.offices (office_code, name_en, office_level, parent_id, geo_district_id)"
        " SELECT 'B21P-' || lpad(g::text, 5, '0'), 'B21P Branch ' || g, 'branch', %s, %s"
        " FROM generate_series(1, 5000) AS g",
        (offices["zone_a"], district),
    )
    headers = await _viewer(auth_env, "b21_speed")
    params = {"q": "B21P-0*", "page": "3", "sort": "name"}
    await auth_env.client.get(URL, params=params, headers=headers)  # warm up

    started = time.perf_counter()
    response = await auth_env.client.get(URL, params=params, headers=headers)
    elapsed_ms = (time.perf_counter() - started) * 1000
    assert response.status_code == 200, response.text
    assert response.json()["total"] == 5000 and len(response.json()["items"]) == 25
    assert elapsed_ms < 300, f"list page took {elapsed_ms:.0f} ms"
