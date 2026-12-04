"""b76: the CSV dry run reports insert / duplicate / unmatched per row; commit inserts;
the CSV is all-or-nothing on a malformed row."""

from typing import Any

from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b73_device_push import att_admin, device_with_key, register_id, staff

IMPORT = "/api/v1/attendance/import"
HEADER = "device_code,enrol_id,punched_at\n"


def csv_file(body: str) -> dict[str, Any]:
    return {"files": {"file": ("punches.csv", (HEADER + body).encode("utf-8"), "text/csv")}}


async def punch_count(env: AuthEnv) -> int:
    await as_user(env.conn, env.superadmin_id)
    cur = await env.conn.execute("SELECT count(*) FROM hr.attendance_punches WHERE enrol_id LIKE 'B76-%'")
    row = await cur.fetchone()
    assert row is not None
    return int(row[0])


async def test_import_csv(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B76")
    admin = await att_admin(auth_env, "b76_admin")
    employee = await staff(auth_env, "B76-1", offices["branch_a"], "B76 Importer")
    await register_id(auth_env, admin, employee, "biometric", "B76-ENR-1")
    await device_with_key(auth_env, admin, "B76-DEV", offices["branch_a"])
    client = auth_env.client

    first = await client.post(
        IMPORT,
        params={"commit": "true"},
        **csv_file("B76-DEV,B76-ENR-1,2026-11-10T09:00:00+06:00\n"),
        headers=admin,
    )
    assert first.status_code == 200, first.text
    assert first.json()["committed"] is True and first.json()["import"]["rows_inserted"] == 1

    rows = (
        "B76-DEV,B76-ENR-1,2026-11-10T09:00:00+06:00\n"  # already stored
        "B76-DEV,B76-ENR-1,2026-11-10T17:00:00+06:00\n"  # new
        "B76-DEV,B76-ENR-9,2026-11-10T09:05:00+06:00\n"  # nobody has this ID
        "B76-DEV,B76-ENR-1,2026-11-10T17:00:00+06:00\n"  # repeated in the file
    )
    dry = await client.post(IMPORT, **csv_file(rows), headers=admin)
    assert dry.status_code == 200, dry.text
    assert dry.json()["committed"] is False
    assert [(r["line"], r["result"]) for r in dry.json()["rows"]] == [
        (2, "duplicate"),
        (3, "insert"),
        (4, "unmatched"),
        (5, "duplicate"),
    ]
    assert await punch_count(auth_env) == 1  # the dry run stored nothing

    committed = await client.post(IMPORT, params={"commit": "true"}, **csv_file(rows), headers=admin)
    assert committed.status_code == 200, committed.text
    result = committed.json()["import"]
    assert (result["rows_total"], result["rows_duplicate"], result["rows_unmatched"]) == (4, 2, 1)
    assert await punch_count(auth_env) == 3

    malformed = "B76-DEV,B76-ENR-1,2026-11-11T09:00:00+06:00\nB76-DEV,B76-ENR-1,not-a-time\n"
    bad = await client.post(IMPORT, params={"commit": "true"}, **csv_file(malformed), headers=admin)
    assert bad.status_code == 422 and bad.json()["error"]["detail"] == {"line": 3}
    unknown = await client.post(
        IMPORT,
        params={"commit": "true"},
        **csv_file("NO-SUCH-DEV,B76-ENR-1,2026-11-11T09:00:00+06:00\n"),
        headers=admin,
    )
    assert unknown.status_code == 422
    assert await punch_count(auth_env) == 3  # nothing from the rejected files
