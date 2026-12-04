"""b126: September 2026 has 22 working days; an officer absent on the 2nd and 3rd attends
20; the finalised run's lunch subsidy shows 22, 20 and 400000 (20 x Tk 200)."""

import json

from tests.conftest import AuthEnv, as_user
from tests.test_b111_fixation import calendar, new_run, officer, pay_env, step


async def test_lunch_subsidy(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B126")
    client = auth_env.client
    conn = auth_env.conn
    emp = await officer(auth_env, pe, "B126-1", "B126 Officer")
    await as_user(conn, auth_env.superadmin_id)
    await conn.execute(
        "INSERT INTO hr.employee_device_ids (employee_id, device_kind, enrol_id, valid_from)"
        " VALUES (%s, 'biometric', 'B126-ENR-1', '2026-01-01')",
        (emp,),
    )
    punches = await conn.execute(
        "SELECT jsonb_agg(jsonb_build_object('device_kind', 'biometric', 'enrol_id', 'B126-ENR-1',"
        " 'punched_at', to_char(d.d, 'YYYY-MM-DD') || ' ' || t.t || '+06'))"
        " FROM generate_series(DATE '2026-09-01', DATE '2026-09-30', interval '1 day') AS d (d)"
        " CROSS JOIN (VALUES ('09:00'), ('17:00')) AS t (t)"
        " WHERE extract(isodow FROM d.d) NOT IN (5, 6)"
        " AND d.d::date NOT IN (DATE '2026-09-02', DATE '2026-09-03')"
    )
    row = await punches.fetchone()
    assert row is not None
    await conn.execute("SELECT hr.import_punches('b126', NULL, %s::jsonb)", (json.dumps(row[0]),))
    await conn.execute(
        "SELECT hr.process_attendance(g::date, %s)"
        " FROM generate_series(DATE '2026-09-01', DATE '2026-09-30', interval '1 day') AS g",
        (pe.offices["branch_a"],),
    )

    cal = await calendar(auth_env, pe, "2026-09", "2026-09-01", "2026-09-30")
    run = await new_run(auth_env, pe, cal)
    run = (await step(auth_env, pe.maker, run, "calculate")).json()
    run = (await step(auth_env, pe.checker, run, "approve")).json()
    assert (await step(auth_env, pe.checker, run, "finalise")).status_code == 200

    r = await client.get(f"/api/v1/pay-runs/{run['id']}/lunch-subsidy", headers=pe.maker)
    assert r.status_code == 200, r.text
    rows = [x for x in r.json()["items"] if x["employee_id"] == str(emp)]
    assert len(rows) == 1
    assert rows[0]["working_days"] == 22 and rows[0]["attended_days"] == 20
    assert rows[0]["amount_poisha"] == 400000
