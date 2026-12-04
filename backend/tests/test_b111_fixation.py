"""b111: a single pay fixation is drafted by a maker and issued by a second user; the
employee's current pay changes; the maker cannot issue their own.

This module also holds the payroll helpers used by b112-b124 (pay_env, run_ready...)."""

import uuid
from dataclasses import dataclass
from typing import Any

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import hr_headers
from tests.test_b73_device_push import staff

ALL = ("view", "create", "edit", "approve")


@dataclass
class PayEnv:
    offices: dict[str, uuid.UUID]
    maker: dict[str, str]
    checker: dict[str, str]
    maker_id: uuid.UUID
    checker_id: uuid.UUID
    grade_id: uuid.UUID
    prefix: str


async def user_id(env: AuthEnv, username: str) -> uuid.UUID:
    return await fetch_val(env.conn, "SELECT id FROM hr.app_users WHERE username = %s", (username,))


async def pay_env(env: AuthEnv, prefix: str, basic: int = 5441000) -> PayEnv:
    """Offices, a maker and a checker (all actions on payroll_runs and pay_fixation), and a
    test pay scale with one grade (6) of 5 steps starting at `basic`."""
    offices = await make_offices(env, prefix)
    grants = {
        "payroll_runs": ALL,
        "pay_fixation": ALL,
        "employee_records": ("view",),
        "promotions": ("view", "create"),
        "provident_fund": ("view",),
        "salary_allowances": ALL,
        "income_tax": ALL,
    }
    p = prefix.lower()
    maker = await hr_headers(env, f"{p}_maker", grants)
    checker = await hr_headers(env, f"{p}_checker", grants)
    await as_user(env.conn, env.superadmin_id)
    scale = await fetch_val(
        env.conn,
        "INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, annual_increment_bps,"
        " step_rounding_poisha)"
        " VALUES (%s, %s, '2005-01-01', 500, 1000) RETURNING id",
        (f"{p}_scale", f"{prefix} Pay Scale"),
    )
    grade = await fetch_val(
        env.conn,
        "INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)"
        " VALUES (%s, 6, %s, %s) RETURNING id",
        (scale, basic, basic * 2),
    )
    await env.conn.execute("SELECT hr.generate_grade_steps(%s)", (grade,))
    return PayEnv(
        offices,
        maker,
        checker,
        await user_id(env, f"{p}_maker"),
        await user_id(env, f"{p}_checker"),
        grade,
        prefix,
    )


async def issued_fixation(
    env: AuthEnv, pe: PayEnv, employee_id: uuid.UUID, step: int = 1, since: str = "2010-01-01"
) -> None:
    """An issued initial fixation (made by the maker, issued by superadmin)."""
    await as_user(env.conn, pe.maker_id)
    basic = await fetch_val(
        env.conn,
        "SELECT basic_poisha FROM hr.pay_grade_steps WHERE pay_grade_id = %s AND step_no = %s",
        (pe.grade_id, step),
    )
    fix = await fetch_val(
        env.conn,
        "INSERT INTO hr.pay_fixations (employee_id, pay_grade_id, step_no, basic_poisha, fixation_kind,"
        " effective_from) VALUES (%s, %s, %s, %s, 'initial', %s) RETURNING id",
        (employee_id, pe.grade_id, step, basic, since),
    )
    await as_user(env.conn, env.superadmin_id)
    await env.conn.execute("UPDATE hr.pay_fixations SET status = 'issued' WHERE id = %s", (fix,))


async def employed_since(env: AuthEnv, employee_id: uuid.UUID, since: str) -> None:
    """staff() records 'employed' from 2015; move it to the joining date."""
    await as_user(env.conn, env.superadmin_id)
    await env.conn.execute(
        "UPDATE hr.employee_status_history SET effective_from = %s WHERE employee_id = %s",
        (since, employee_id),
    )
    await env.conn.execute("SELECT hr.refresh_employee_current(current_date, %s)", (employee_id,))


async def pf_account(
    env: AuthEnv, employee_id: uuid.UUID, office_id: uuid.UUID, since: str = "2010-01-01"
) -> None:
    await as_user(env.conn, env.superadmin_id)
    acc = await fetch_val(
        env.conn,
        "INSERT INTO hr.pf_accounts (employee_id, alphabet, opened_on, first_posting_office_id)"
        " VALUES (%s, 'T', %s, %s) RETURNING id",
        (employee_id, since, office_id),
    )
    await env.conn.execute(
        "INSERT INTO hr.pf_contribution_rates (account_id, rate_bps, effective_from) VALUES (%s, 1000, %s)",
        (acc, since),
    )


async def officer(
    env: AuthEnv,
    pe: PayEnv,
    no: str,
    name: str,
    *,
    bank: bool = True,
    office: str = "branch_a",
    since: str = "2010-01-01",
    born: str = "1985-01-01",
) -> uuid.UUID:
    """An employed officer since `since` with an issued fixation, a PF account and (unless
    bank=False) a bank account set through the API."""
    from datetime import date  # noqa: PLC0415

    emp = await staff(
        env,
        no,
        pe.offices[office],
        name,
        joining_date=date.fromisoformat(since),
        date_of_birth=date.fromisoformat(born),
    )
    await employed_since(env, emp, since)
    await issued_fixation(env, pe, emp, since=since)
    await pf_account(env, emp, pe.offices[office], since)
    if bank:
        r = await env.client.post(
            f"/api/v1/employees/{emp}/bank-accounts",
            json={
                "bank_name": "Rajshahi Krishi Unnayan Bank",
                "branch_name": "Test",
                "account_no": f"{no}-0001",
                "effective_from": since,
            },
            headers=pe.maker,
        )
        assert r.status_code == 201, r.text
    return emp


async def calendar(
    env: AuthEnv,
    pe: PayEnv,
    period: str = "2026-11",
    start: str = "2026-11-01",
    end: str = "2026-11-30",
    code: str | None = None,
) -> dict[str, Any]:
    """A normal test cycle (once per prefix) and one calendar, through the API."""
    client = env.client
    cycle_code = code or f"{pe.prefix.lower()}_monthly"
    found = await client.get("/api/v1/pay-cycles", params={"f.code.eq": cycle_code}, headers=pe.maker)
    assert found.status_code == 200, found.text
    if found.json()["items"]:
        cycle = found.json()["items"][0]
    else:
        r = await client.post(
            "/api/v1/pay-cycles",
            json={"cycle_code": cycle_code, "cycle_kind": "normal", "name_en": f"{pe.prefix} monthly"},
            headers=pe.maker,
        )
        assert r.status_code == 201, r.text
        cycle = r.json()
    r = await client.post(
        "/api/v1/pay-calendars",
        json={
            "cycle_id": cycle["id"],
            "period_key": period,
            "period_start": start,
            "period_end": end,
            "pay_date": end,
        },
        headers=pe.maker,
    )
    assert r.status_code == 201, r.text
    return r.json()


async def officers_payroll(env: AuthEnv, pe: PayEnv) -> str:
    r = await env.client.get("/api/v1/payrolls", params={"f.code.eq": "officers"}, headers=pe.maker)
    assert r.status_code == 200, r.text
    return r.json()["items"][0]["id"]


async def new_run(env: AuthEnv, pe: PayEnv, cal: dict[str, Any], scope: str = "division") -> dict[str, Any]:
    r = await env.client.post(
        "/api/v1/pay-runs",
        json={
            "payroll_id": await officers_payroll(env, pe),
            "calendar_id": cal["id"],
            "office_scope_id": str(pe.offices[scope]),
        },
        headers=pe.maker,
    )
    assert r.status_code == 201, r.text
    return r.json()


async def step(env: AuthEnv, headers: dict[str, str], run: dict[str, Any], name: str, **extra: Any) -> Any:
    return await env.client.post(
        f"/api/v1/pay-runs/{run['id']}/{name}", json={"version": run["version"], **extra}, headers=headers
    )


async def test_single_fixation(auth_env: AuthEnv) -> None:
    pe = await pay_env(auth_env, "B111")
    client = auth_env.client
    from datetime import date  # noqa: PLC0415

    emp = await staff(
        auth_env, "B111-1", pe.offices["branch_a"], "B111 Officer", joining_date=date(2020, 1, 1)
    )

    r = await client.post(
        "/api/v1/pay-fixations",
        json={
            "employee_id": str(emp),
            "pay_grade_id": str(pe.grade_id),
            "step_no": 2,
            "fixation_kind": "initial",
            "effective_from": "2020-01-01",
            "order_no": "B111/1",
        },
        headers=pe.maker,
    )
    assert r.status_code == 201, r.text
    fix = r.json()
    step2 = await fetch_val(
        auth_env.conn,
        "SELECT basic_poisha FROM hr.pay_grade_steps WHERE pay_grade_id = %s AND step_no = 2",
        (pe.grade_id,),
    )
    assert fix["status"] == "draft" and fix["basic_poisha"] == step2 and fix["grade_no"] == 6

    # The maker cannot issue their own fixation.
    r = await client.post(
        f"/api/v1/pay-fixations/{fix['id']}/issue", json={"version": fix["version"]}, headers=pe.maker
    )
    assert r.status_code in (403, 422), r.text
    assert "maker" in r.json()["error"]["message"].lower()

    r = await client.post(
        f"/api/v1/pay-fixations/{fix['id']}/issue", json={"version": fix["version"]}, headers=pe.checker
    )
    assert r.status_code == 200, r.text
    assert r.json()["status"] == "issued"

    r = await client.get(f"/api/v1/employees/{emp}/pay-on", params={"date": "2026-01-01"}, headers=pe.maker)
    assert r.status_code == 200, r.text
    assert r.json()["basic_poisha"] == step2 and r.json()["step_no"] == 2
    await as_user(auth_env.conn, auth_env.superadmin_id)
    current = await fetch_val(
        auth_env.conn, "SELECT current_basic_poisha FROM hr.employees WHERE id = %s", (emp,)
    )
    assert current == step2

    # Before the fixation there is no pay.
    r = await client.get(f"/api/v1/employees/{emp}/pay-on", params={"date": "2019-01-01"}, headers=pe.maker)
    assert r.status_code == 404

    # Listing and filters.
    r = await client.get(
        "/api/v1/pay-fixations", params={"f.employee.eq": str(emp), "f.status.eq": "issued"}, headers=pe.maker
    )
    assert r.status_code == 200 and r.json()["total"] == 1
