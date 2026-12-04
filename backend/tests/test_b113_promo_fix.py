"""b113: a cashier on the top step of grade 11 (3023000) promoted to Officer is proposed
step 8 of grade 9 (3099000, the 'next above' basic); the joined promotion then leaves the
without-fixation list."""

from datetime import date

from app.db import fetch_one, fetch_val
from tests.conftest import AuthEnv, as_user
from tests.test_b73_device_push import staff
from tests.test_b111_fixation import pay_env


async def test_promotion_fixation(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B113")
    client = auth_env.client
    conn = auth_env.conn
    emp = await staff(
        auth_env,
        "B113-1",
        pe.offices["branch_a"],
        "B113 Cashier",
        joining_date=date(2000, 1, 1),
        date_of_birth=date(1975, 1, 1),
    )
    await as_user(conn, auth_env.superadmin_id)
    # Cashier posting (staff() posts as officer: end it and post as cashier).
    await conn.execute(
        "UPDATE hr.employee_postings SET designation_id = (SELECT id FROM hr.designations WHERE desig_code ="
        " 'cashier'), post_id = (SELECT id FROM hr.posts WHERE post_code = 'cashier') WHERE employee_id = %s",
        (emp,),
    )
    top = await fetch_one(
        conn,
        "SELECT g.id AS grade_id, st.step_no, st.basic_poisha FROM hr.pay_grades g"
        " JOIN hr.pay_scales s ON s.id = g.pay_scale_id JOIN hr.pay_grade_steps st ON st.pay_grade_id = g.id"
        " WHERE s.is_current AND g.grade_no = 11 ORDER BY st.step_no DESC LIMIT 1",
    )
    assert top is not None and top["basic_poisha"] == 3023000
    await as_user(conn, pe.maker_id)
    fix = await fetch_val(
        conn,
        "INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind,"
        " effective_from) VALUES (%s, %s, %s, %s, 'initial', '2015-01-01') RETURNING id",
        (emp, top["grade_id"], top["step_no"], top["basic_poisha"]),
    )
    await as_user(conn, auth_env.superadmin_id)
    await conn.execute("UPDATE hr.pay_fixations SET status = 'issued' WHERE id = %s", (fix,))
    await as_user(conn, pe.maker_id)
    order = await fetch_val(
        conn,
        "INSERT INTO hr.promotion_orders (order_no, order_date, employee_id, to_designation_id, to_post_id,"
        " to_office_id, promotion_effective_date)"
        " SELECT 'B113-PR-1', '2026-02-15', %s, d.id, p.id, %s, '2026-02-15'"
        " FROM hr.designations d, hr.posts p"
        " WHERE d.desig_code = 'officer' AND p.post_code = 'second_officer'"
        " RETURNING id",
        (emp, pe.offices["branch_a"]),
    )
    await as_user(conn, auth_env.superadmin_id)
    await conn.execute("UPDATE hr.promotion_orders SET status = 'issued' WHERE id = %s", (order,))
    await conn.execute(
        "UPDATE hr.promotion_orders SET status = 'joined', joined_on = '2026-03-01' WHERE id = %s", (order,)
    )

    url = "/api/v1/pay-fixations/promotions-without-fixation"
    r = await client.get(url, params={"f.employee.eq": str(emp)}, headers=pe.maker)
    assert r.status_code == 200, r.text
    assert [i["promotion_order_id"] for i in r.json()["items"]] == [str(order)]

    r = await client.post(
        "/api/v1/pay-fixations/propose-promotion", json={"promotion_order_id": str(order)}, headers=pe.maker
    )
    assert r.status_code == 201, r.text
    prop = r.json()
    assert prop["status"] == "draft" and prop["fixation_kind"] == "promotion"
    assert prop["grade_no"] == 9 and prop["step_no"] == 8 and prop["basic_poisha"] == 3099000
    assert prop["previous_basic_poisha"] == 3023000

    r = await client.get(url, params={"f.employee.eq": str(emp)}, headers=pe.maker)
    assert r.json()["items"] == []
