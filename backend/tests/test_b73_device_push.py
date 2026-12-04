"""b73: a device with a rotated key pushes 3 punches (inserted 3); the same push again gives
duplicates 3; a wrong key gives 401; a cookie session on this route is ignored.

Also holds the attendance test helpers used by b74 to b86."""

import uuid
from typing import Any

from tests.conftest import SELF_SERVICE, AuthEnv, as_user, cookie_auth, login, make_offices, user_headers
from tests.test_b35_list_search import PASSWORD, hr_headers, make_employee
from tests.test_b49_appointments import employed

PUSH = "/api/v1/devices/punches"
ATTENDANCE_ALL = ("view", "create", "edit", "approve")


async def staff(env: AuthEnv, no: str, office_id: uuid.UUID, name: str, **kw: Any) -> uuid.UUID:
    """An employed test employee posted at office_id."""
    employee_id = await make_employee(env, no, office_id, name, **kw)
    await employed(env, employee_id)
    return employee_id


async def self_user(env: AuthEnv, username: str, employee_id: uuid.UUID) -> dict[str, str]:
    """A self-service user linked to employee_id, signed in; returns its headers."""
    headers = await user_headers(env, username, PASSWORD, SELF_SERVICE)
    await as_user(env.conn, env.superadmin_id)
    await env.conn.execute(
        "UPDATE hr.app_users SET employee_id = %s WHERE username = %s", (employee_id, username)
    )
    return headers


async def att_admin(env: AuthEnv, username: str) -> dict[str, str]:
    """A user with every action on attendance and leave (all offices)."""
    return await hr_headers(
        env,
        username,
        {
            "attendance": ATTENDANCE_ALL,
            "leave": ATTENDANCE_ALL,
            "employee_records": ("view", "create", "edit"),
        },
    )


async def device_with_key(
    env: AuthEnv, headers: dict[str, str], code: str, office_id: uuid.UUID, kind: str = "biometric"
) -> tuple[dict[str, Any], str]:
    """A new device and its freshly rotated key."""
    created = await env.client.post(
        "/api/v1/attendance/devices",
        json={"device_code": code, "device_kind": kind, "office_id": str(office_id)},
        headers=headers,
    )
    assert created.status_code == 201, created.text
    device = created.json()
    assert "api_key_hash" not in device
    rotated = await env.client.post(f"/api/v1/attendance/devices/{device['id']}/rotate-key", headers=headers)
    assert rotated.status_code == 200, rotated.text
    assert rotated.headers["cache-control"] == "no-store"
    key = rotated.json()["api_key"]
    assert len(key) == 40
    return device, key


async def register_id(
    env: AuthEnv, headers: dict[str, str], employee_id: uuid.UUID, kind: str, enrol_id: str
) -> dict[str, Any]:
    response = await env.client.post(
        f"/api/v1/employees/{employee_id}/device-ids",
        json={"device_kind": kind, "enrol_id": enrol_id, "valid_from": "2026-01-01"},
        headers=headers,
    )
    assert response.status_code == 201, response.text
    return response.json()


def punch_rows(enrol_id: str, times: tuple[str, ...]) -> dict[str, Any]:
    return {"rows": [{"enrol_id": enrol_id, "punched_at": t} for t in times]}


async def test_device_push(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B73")
    admin = await att_admin(auth_env, "b73_admin")
    employee = await staff(auth_env, "B73-1", offices["branch_a"], "B73 Puncher")
    await register_id(auth_env, admin, employee, "biometric", "B73-ENR-1")
    device, key = await device_with_key(auth_env, admin, "B73-DEV-1", offices["branch_a"])
    client = auth_env.client

    body = punch_rows(
        "B73-ENR-1", ("2026-11-10T09:00:00+06:00", "2026-11-10T13:00:00+06:00", "2026-11-10T17:05:00+06:00")
    )
    first = await client.post(PUSH, json=body, headers={"X-Device-Key": key})
    assert first.status_code == 200, first.text
    assert (first.json()["inserted"], first.json()["duplicates"], first.json()["unmatched"]) == (3, 0, 0)

    again = await client.post(PUSH, json=body, headers={"X-Device-Key": key})
    assert again.status_code == 200, again.text
    assert (again.json()["inserted"], again.json()["duplicates"]) == (0, 3)

    # The punches belong to the employee and to this device; the import was made by the
    # service account.
    await as_user(auth_env.conn, auth_env.superadmin_id)
    cur = await auth_env.conn.execute(
        "SELECT count(*), count(*) FILTER (WHERE device_id = %s) FROM hr.attendance_punches"
        " WHERE employee_id = %s",
        (device["id"], employee),
    )
    assert await cur.fetchone() == (3, 3)
    cur = await auth_env.conn.execute(
        "SELECT u.username FROM hr.attendance_imports i JOIN hr.app_users u ON u.id = i.imported_by"
        " WHERE i.id = %s",
        (first.json()["import_id"],),
    )
    assert await cur.fetchone() == ("svc_attendance",)

    wrong = await client.post(PUSH, json=body, headers={"X-Device-Key": "x" * 40})
    assert wrong.status_code == 401 and wrong.json()["error"]["code"] == "invalid_device_key"
    missing = await client.post(PUSH, json=body)
    assert missing.status_code == 401

    # A signed-in user's cookie (even without a CSRF token) neither authenticates nor
    # blocks the route: only the device key counts.
    signed_in = await login(client, "b73_admin", PASSWORD)
    cookie = cookie_auth(signed_in, with_csrf=False)
    with_cookie = await client.post(PUSH, json=body, headers=cookie)
    assert with_cookie.status_code == 401, with_cookie.text
    cookie_and_key = await client.post(PUSH, json=body, headers={**cookie, "X-Device-Key": key})
    assert cookie_and_key.status_code == 200 and cookie_and_key.json()["duplicates"] == 3

    # A deactivated device's key stops working.
    listed = await client.get("/api/v1/attendance/devices", params={"q": "B73-DEV-1"}, headers=admin)
    current = listed.json()["items"][0]
    off = await client.patch(
        f"/api/v1/attendance/devices/{device['id']}",
        json={"version": current["version"], "is_active": False},
        headers=admin,
    )
    assert off.status_code == 200, off.text
    stopped = await client.post(PUSH, json=body, headers={"X-Device-Key": key})
    assert stopped.status_code == 401
