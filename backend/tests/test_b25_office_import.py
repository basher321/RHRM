"""b25: office CSV import. A child before its parent imports in a dry run with every row
'ok' (and nothing is kept); a bad parent code fails only that row; commit applies all
rows or none. Also: a 600-row dry run in under 5 seconds."""

import time

from app.db import fetch_val
from tests.conftest import AuthEnv, approval_rules_off, as_user, make_offices, make_role, user_headers

URL = "/api/v1/admin/offices/import"
HEADER = (
    "office_code,name_en,name_bn,office_level,parent_code,district_code,"
    "address_line,phone,email,opened_on"
)


def csv_file(lines: list[str]) -> dict:
    # With a byte-order mark, as Excel writes it.
    return {"file": ("offices.csv", ("\n".join([HEADER, *lines]) + "\n").encode("utf-8-sig"), "text/csv")}


async def _setup(env: AuthEnv, prefix: str) -> tuple[dict[str, str], str]:
    await make_offices(env, prefix)
    await approval_rules_off(env, "organisation")
    await make_role(env, f"{prefix.lower()}_importer", {"organisation": ("view", "create")})
    headers = await user_headers(
        env,
        f"{prefix.lower()}_admin",
        "B25-Admin-Pass-2026",
        ((f"{prefix.lower()}_importer", "all_offices", None),),
    )
    await as_user(env.conn, env.superadmin_id)
    district = await fetch_val(env.conn, "SELECT code FROM hr.geo_districts ORDER BY code LIMIT 1")
    return headers, district


async def _exists(env: AuthEnv, code: str) -> bool:
    await as_user(env.conn, env.superadmin_id)
    return bool(await fetch_val(env.conn, "SELECT count(*) FROM hr.offices WHERE office_code = %s", (code,)))


async def test_office_import(auth_env: AuthEnv) -> None:
    headers, district = await _setup(auth_env, "B25")
    client = auth_env.client
    good = [
        f"B25-BR1,B25 Branch 1,,branch,B25-ZN1,{district},,,,2020-01-01",  # child first
        f"B25-ZN1,B25 Zone 1,,zone,B25-DIVISION,{district},,,,",
    ]
    bad = [*good, f"B25-BR2,B25 Branch 2,,branch,B25-NOPE,{district},,,,"]

    dry = await client.post(URL, params={"commit": "false"}, files=csv_file(good), headers=headers)
    assert dry.status_code == 200, dry.text
    assert [r["result"] for r in dry.json()["results"]] == ["ok", "ok"]
    assert dry.json()["committed"] is False
    assert not await _exists(auth_env, "B25-ZN1")

    dry_bad = await client.post(URL, files=csv_file(bad), headers=headers)  # commit defaults to false
    assert dry_bad.status_code == 200, dry_bad.text
    results = {r["office_code"]: r["result"] for r in dry_bad.json()["results"]}
    assert results["B25-BR1"] == "ok" and results["B25-ZN1"] == "ok"
    assert "B25-NOPE" in results["B25-BR2"]
    assert dry_bad.json()["failed"] == 1

    commit_bad = await client.post(URL, params={"commit": "true"}, files=csv_file(bad), headers=headers)
    assert commit_bad.status_code == 422, commit_bad.text
    assert commit_bad.json()["error"]["code"] == "import_failed"
    assert not await _exists(auth_env, "B25-ZN1") and not await _exists(auth_env, "B25-BR1")

    commit_good = await client.post(URL, params={"commit": "true"}, files=csv_file(good), headers=headers)
    assert commit_good.status_code == 200, commit_good.text
    assert commit_good.json()["committed"] is True
    assert await _exists(auth_env, "B25-ZN1") and await _exists(auth_env, "B25-BR1")

    # Header check.
    wrong = {"file": ("x.csv", b"office_code,name\nA,B\n", "text/csv")}
    response = await client.post(URL, files=wrong, headers=headers)
    assert response.status_code == 422 and response.json()["error"]["code"] == "bad_header"


async def test_office_import_speed(auth_env: AuthEnv) -> None:
    """Non-functional rule: 600 rows (dry run) in under 5 s; children listed before parents."""
    headers, district = await _setup(auth_env, "B25S")
    lines = [f"B25S-BR{n:03d},B25S Branch {n},,branch,B25S-ZN,{district},,,," for n in range(1, 600)]
    lines.append(f"B25S-ZN,B25S Zone,,zone,B25S-DIVISION,{district},,,,")

    started = time.perf_counter()
    response = await auth_env.client.post(URL, files=csv_file(lines), headers=headers)
    elapsed = time.perf_counter() - started
    assert response.status_code == 200, response.text
    assert response.json()["rows"] == 600 and response.json()["failed"] == 0
    assert elapsed < 5, f"600-row dry run took {elapsed:.1f} s"
