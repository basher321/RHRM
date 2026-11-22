"""b47: the designations lookup returns active rows with their grade; the offices lookup
is limited to the user's scope (also with ?all=true for a zone user)."""

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers


async def test_lookups(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B47")
    await as_user(auth_env.conn, auth_env.superadmin_id)
    rank = await fetch_val(auth_env.conn, "SELECT max(rank_order) + 1 FROM hr.designations")
    await auth_env.conn.execute(
        "INSERT INTO hr.designations (desig_code, short_name, name_en, staff_category, rank_order, is_active)"
        " VALUES ('b47_retired', 'B47', 'B47 Retired Designation', 'officer', %s, false)",
        (rank,),
    )
    zone = await hr_headers(
        auth_env,
        "b47_zone",
        {"employee_records": ("view",)},
        ("office_tree", offices["zone_a"]),
        home_office_id=offices["zone_a"],
    )
    client = auth_env.client

    designations = await client.get("/api/v1/lookups/designations", headers=zone)
    assert designations.status_code == 200, designations.text
    assert designations.headers["cache-control"] == "private, max-age=300"
    rows = designations.json()
    codes = [r["code"] for r in rows]
    assert "b47_retired" not in codes and "officer" in codes
    assert all({"id", "code", "name_en", "name_bn", "extra"} <= set(r) for r in rows)
    assert all("grade_no" in r["extra"] for r in rows)
    officer = next(r for r in rows if r["code"] == "officer")
    assert officer["extra"]["grade_no"] == 9

    for params in ({}, {"all": "true"}):
        found = await client.get("/api/v1/lookups/offices", params=params, headers=zone)
        assert found.status_code == 200, found.text
        ids = {r["id"] for r in found.json()}
        assert {str(offices["zone_a"]), str(offices["branch_a"])} <= ids
        assert str(offices["branch_b"]) not in ids and str(offices["zone_b"]) not in ids

    branches = await client.get("/api/v1/lookups/offices", params={"level": "branch"}, headers=zone)
    assert {r["id"] for r in branches.json()} == {str(offices["branch_a"])}

    assert (await client.get("/api/v1/lookups/planets", headers=zone)).status_code == 404
