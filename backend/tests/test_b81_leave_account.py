"""b81: the leave account shows earned, taken and balance matching the ledger.

Also holds the leave test helpers used by b82 to b86."""

import uuid
from typing import Any

from tests.conftest import AuthEnv, make_offices
from tests.test_b35_list_search import hr_headers
from tests.test_b73_device_push import att_admin, staff

APPS = "/api/v1/leave/applications"
LEAVE_ALL = ("view", "create", "edit", "approve")


async def leave_type_id(env: AuthEnv, headers: dict[str, str], code: str) -> str:
    listed = await env.client.get("/api/v1/leave/types", params={"f.code.eq": code}, headers=headers)
    assert listed.status_code == 200, listed.text
    return listed.json()["items"][0]["id"]


async def checker(env: AuthEnv, username: str) -> dict[str, str]:
    """A second user with every leave action (for maker-checker steps)."""
    return await hr_headers(env, username, {"leave": LEAVE_ALL, "employee_records": ("view",)})


async def opening(
    env: AuthEnv, headers: dict[str, str], employee_id: uuid.UUID, type_id: str, days_x100: int, on: str
) -> dict[str, Any]:
    response = await env.client.post(
        f"/api/v1/employees/{employee_id}/leave-ledger/opening",
        json={
            "leave_type_id": type_id,
            "entry_side": "credit",
            "days_x100": days_x100,
            "entry_date": on,
            "remarks": "Opening balance",
        },
        headers=headers,
    )
    assert response.status_code == 201, response.text
    return response.json()


async def apply_and_approve(
    env: AuthEnv,
    maker: dict[str, str],
    approver: dict[str, str],
    employee_id: uuid.UUID,
    type_id: str,
    start: str,
    end: str,
) -> dict[str, Any]:
    applied = await env.client.post(
        APPS,
        json={
            "employee_id": str(employee_id),
            "leave_type_id": type_id,
            "from_date": start,
            "to_date": end,
            "reason": "Family visit",
        },
        headers=maker,
    )
    assert applied.status_code == 201, applied.text
    approved = await env.client.post(
        f"{APPS}/{applied.json()['id']}/approve",
        json={"version": applied.json()["version"]},
        headers=approver,
    )
    assert approved.status_code == 200, approved.text
    assert approved.json()["status"] == "approved"
    return approved.json()


def by_code(account: list[dict[str, Any]], code: str) -> dict[str, Any]:
    return next(a for a in account if a["leave_code"] == code)


async def test_leave_account(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B81")
    admin = await att_admin(auth_env, "b81_admin")
    approver = await checker(auth_env, "b81_checker")
    employee = await staff(auth_env, "B81-1", offices["branch_a"], "B81 Holder")
    earned = await leave_type_id(auth_env, admin, "earned_full")
    client = auth_env.client

    # 6 days carried in from 2025, 2 days added in 2026, 2 days taken in December 2026.
    await opening(auth_env, admin, employee, earned, 600, "2025-12-31")
    adjusted = await client.post(
        f"/api/v1/employees/{employee}/leave-ledger/adjustment",
        json={
            "leave_type_id": earned,
            "entry_side": "credit",
            "days_x100": 200,
            "entry_date": "2026-06-30",
            "remarks": "Correction of 2025 accrual",
        },
        headers=admin,
    )
    assert adjusted.status_code == 201, adjusted.text
    await apply_and_approve(auth_env, admin, approver, employee, earned, "2026-12-01", "2026-12-02")

    account = await client.get(
        f"/api/v1/employees/{employee}/leave-account", params={"as_of": "2026-12-31"}, headers=admin
    )
    assert account.status_code == 200, account.text
    row = by_code(account.json(), "earned_full")
    assert (row["earned_days"], row["at_credit_days"], row["taken_days"], row["balance_days"]) == (
        "2.00",
        "8.00",
        "2.00",
        "6.00",
    )
    assert row["period_of_duty_days"] == 365

    ledger = await client.get(
        f"/api/v1/employees/{employee}/leave-ledger", params={"type": "earned_full"}, headers=admin
    )
    assert ledger.status_code == 200, ledger.text
    entries = [(r["entry_kind"], r["entry_side"], r["days_x100"]) for r in ledger.json()]
    assert entries == [("opening", "credit", 600), ("adjustment", "credit", 200), ("taken", "debit", 200)]
    credits = sum(d for _, side, d in entries if side == "credit")
    debits = sum(d for _, side, d in entries if side == "debit")
    assert row["balance_x100"] == credits - debits

    # A ledger row without remarks, or by a user without approve, is refused.
    viewer = await hr_headers(
        auth_env, "b81_viewer", {"leave": ("view", "create"), "employee_records": ("view",)}
    )
    refused = await client.post(
        f"/api/v1/employees/{employee}/leave-ledger/adjustment",
        json={"leave_type_id": earned, "entry_side": "debit", "days_x100": 100, "entry_date": "2026-07-01"},
        headers=viewer,
    )
    assert refused.status_code == 403
