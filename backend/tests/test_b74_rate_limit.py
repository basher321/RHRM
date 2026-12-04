"""b74: 61 pushes in a minute from one device give 429 on the last."""

from tests.conftest import AuthEnv, make_offices
from tests.test_b73_device_push import PUSH, att_admin, device_with_key, punch_rows


async def test_rate_limit(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B74")
    admin = await att_admin(auth_env, "b74_admin")
    _, key = await device_with_key(auth_env, admin, "B74-DEV-1", offices["branch_a"])
    _, other_key = await device_with_key(auth_env, admin, "B74-DEV-2", offices["branch_a"])
    body = punch_rows("B74-ENR-1", ("2026-11-10T09:00:00+06:00",))

    statuses = [
        (await auth_env.client.post(PUSH, json=body, headers={"X-Device-Key": key})).status_code
        for _ in range(61)
    ]
    assert statuses[:60] == [200] * 60
    assert statuses[60] == 429

    # The limit is per device.
    other = await auth_env.client.post(PUSH, json=body, headers={"X-Device-Key": other_key})
    assert other.status_code == 200, other.text
