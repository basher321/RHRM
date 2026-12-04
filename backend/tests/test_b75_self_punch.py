"""b75: GPS punch inside and outside the radius via /me; computer_login punch; no ID
registered gives the database message."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b73_device_push import att_admin, register_id, self_user, staff

PUNCH = "/api/v1/me/attendance/punch"
LAT, LON = 24_374_000, 88_604_000  # Rajshahi


async def test_self_punch(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B75")
    admin = await att_admin(auth_env, "b75_admin")
    near = await staff(auth_env, "B75-1", offices["branch_a"], "B75 Near")
    far = await staff(auth_env, "B75-2", offices["branch_a"], "B75 Far")
    none = await staff(auth_env, "B75-3", offices["branch_a"], "B75 No Id")
    client = auth_env.client

    located = await client.put(
        f"/api/v1/offices/{offices['branch_a']}/location",
        json={"latitude_e6": LAT, "longitude_e6": LON},
        headers=admin,
    )
    assert located.status_code == 200, located.text
    await register_id(auth_env, admin, near, "mobile_gps", "B75-GPS-1")
    await register_id(auth_env, admin, near, "computer_login", "b75.near")
    await register_id(auth_env, admin, far, "mobile_gps", "B75-GPS-2")
    me_near = await self_user(auth_env, "b75_near", near)
    me_far = await self_user(auth_env, "b75_far", far)
    me_none = await self_user(auth_env, "b75_none", none)

    inside = await client.post(
        PUNCH,
        json={"kind": "mobile_gps", "lat_e6": LAT + 500, "lon_e6": LON, "accuracy_m": 10},
        headers=me_near,
    )
    assert inside.status_code == 200, inside.text
    assert inside.json()["is_valid"] is True and inside.json()["invalid_reason"] is None

    # About 1.1 km north of the office: stored, but invalid.
    outside = await client.post(
        PUNCH, json={"kind": "mobile_gps", "lat_e6": LAT + 10_000, "lon_e6": LON}, headers=me_far
    )
    assert outside.status_code == 200, outside.text
    assert outside.json()["is_valid"] is False
    assert outside.json()["invalid_reason"] == "outside office radius"

    computer = await client.post(PUNCH, json={"kind": "computer_login"}, headers=me_near)
    assert computer.status_code == 200, computer.text
    assert computer.json()["is_valid"] is True

    again = await client.post(
        PUNCH, json={"kind": "mobile_gps", "lat_e6": LAT, "lon_e6": LON}, headers=me_near
    )
    assert again.status_code == 422 and "less than a minute" in again.json()["error"]["message"]

    no_id = await client.post(
        PUNCH, json={"kind": "mobile_gps", "lat_e6": LAT, "lon_e6": LON}, headers=me_none
    )
    assert no_id.status_code == 422, no_id.text
    assert no_id.json()["error"]["message"].startswith("No mobile_gps ID is registered")

    bad_kind = await client.post(PUNCH, json={"kind": "biometric"}, headers=me_near)
    assert bad_kind.status_code == 422

    # The punches are in the employee's own log.
    log = await client.get(f"/api/v1/employees/{near}/punches", headers=admin)
    assert log.status_code == 200, log.text
    assert sorted(p["device_kind"] for p in log.json()["items"]) == ["computer_login", "mobile_gps"]
