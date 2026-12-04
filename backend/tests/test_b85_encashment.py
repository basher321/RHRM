"""b85: a proposal for a 600-day balance gives 540 days and the right amount; approval by
a second user writes the ledger debit."""

from datetime import date

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b73_device_push import att_admin, staff
from tests.test_b81_leave_account import checker, leave_type_id, opening


async def basic_50000(env: AuthEnv, employee_id: object, maker_username: str) -> None:
    """An issued pay fixation of Tk 50,000 basic (a test scale with one 5000000-poisha
    step), made by the maker and issued by superadmin."""
    conn = env.conn
    await as_user(conn, env.superadmin_id)
    scale = await fetch_val(
        conn,
        "INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps,"
        " step_rounding_poisha) VALUES ('b85_scale', 'B85 Pay Scale', '2020-01-01', 500, 1000) RETURNING id",
    )
    grade = await fetch_val(
        conn,
        "INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)"
        " VALUES (%s, 1, 5000000, 5000000) RETURNING id",
        (scale,),
    )
    await conn.execute("SELECT hr.generate_grade_steps(%s)", (grade,))
    maker = await fetch_val(conn, "SELECT id FROM hr.app_users WHERE username = %s", (maker_username,))
    await as_user(conn, maker)
    fixation = await fetch_val(
        conn,
        "INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind,"
        " effective_from) VALUES (%s, %s, 1, 5000000, 'initial', '2020-01-01') RETURNING id",
        (employee_id, grade),
    )
    await as_user(conn, env.superadmin_id)
    await conn.execute("UPDATE hr.pay_fixations SET status = 'issued' WHERE id = %s", (fixation,))


async def test_encashment(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B85")
    admin = await att_admin(auth_env, "b85_admin")
    approver = await checker(auth_env, "b85_checker")
    employee = await staff(
        auth_env,
        "B85-1",
        offices["branch_a"],
        "B85 Retiring",
        joining_date=date(1990, 1, 1),
        date_of_birth=date(1966, 1, 1),
    )
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "INSERT INTO hr.role_permissions (role_id, resource_id, can_view, can_create, can_edit)"
        " SELECT r.id, res.id, true, true, true FROM hr.roles r, hr.resources res"
        " WHERE r.role_code = 'b85_admin_role' AND res.resource_code = 'pay_fixation'"
    )
    await basic_50000(auth_env, employee, "b85_admin")
    earned = await leave_type_id(auth_env, admin, "earned_full")
    await opening(auth_env, admin, employee, earned, 60000, "2026-01-01")
    client = auth_env.client

    proposed = await client.post(
        f"/api/v1/employees/{employee}/leave-encashments", json={"encash_date": "2026-11-01"}, headers=admin
    )
    assert proposed.status_code == 201, proposed.text
    row = proposed.json()
    assert row["status"] == "draft"
    assert (row["balance_before_x100"], row["days_x100"]) == (60000, 54000)
    assert (row["basic_poisha"], row["amount_poisha"]) == (5000000, 90000000)

    url = f"/api/v1/leave/encashments/{row['id']}/approve"
    own = await client.post(url, json={"version": row["version"]}, headers=admin)
    assert own.status_code == 422 and "creator cannot approve" in own.json()["error"]["message"]

    approved = await client.post(url, json={"version": row["version"]}, headers=approver)
    assert approved.status_code == 200, approved.text
    assert approved.json()["status"] == "approved"

    ledger = await client.get(f"/api/v1/employees/{employee}/leave-ledger", headers=admin)
    debits = [
        (r["entry_kind"], r["days_x100"], r["entry_date"])
        for r in ledger.json()
        if r["entry_side"] == "debit"
    ]
    assert debits == [("encashed", 54000, "2026-11-01")]

    listed = await client.get(
        "/api/v1/leave/encashments", params={"f.employee.eq": str(employee)}, headers=admin
    )
    assert listed.status_code == 200 and listed.json()["total"] == 1
