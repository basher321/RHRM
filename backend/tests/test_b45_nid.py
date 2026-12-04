"""b45: setting an NID returns the last 4 characters only; HR can reveal it and the reveal
is logged; a branch_manager gets 403 not_permitted; neither the value nor the
encryption key appears in the captured log output."""

from app.db import fetch_val
from tests.conftest import TEST_ENC_KEY, AuthEnv, as_user, make_offices, user_headers
from tests.test_b35_list_search import PASSWORD, hr_headers, make_employee

NID = "19851234567890123"  # 17 digits, test value


async def test_nid(auth_env: AuthEnv, log_lines: list[str]) -> None:
    offices = await make_offices(auth_env, "B45")
    employee = await make_employee(auth_env, "B45-1", offices["branch_a"], "B45 Person")
    hr = await hr_headers(auth_env, "b45_hr", {"employee_records": ("view", "edit")})
    manager = await user_headers(
        auth_env,
        "b45_manager",
        PASSWORD,
        (("branch_manager", "own_office", offices["branch_a"]),),
        home_office_id=offices["branch_a"],
    )
    client = auth_env.client
    base = f"/api/v1/employees/{employee}"

    stored = await client.put(f"{base}/nid", json={"value": NID}, headers=hr)
    assert stored.status_code == 200, stored.text
    assert stored.json() == {"field": "nid", "last4": NID[-4:]}
    assert NID not in stored.text

    record = (await client.get(base, headers=hr)).json()
    assert record["nid_last4"] == NID[-4:] and NID not in str(record)

    bad = await client.put(f"{base}/nid", json={"value": "12345"}, headers=hr)
    assert bad.status_code == 422 and "12345" not in bad.text

    revealed = await client.post(f"{base}/reveal", json={"field": "nid"}, headers=hr)
    assert revealed.status_code == 200, revealed.text
    assert revealed.json() == {"field": "nid", "value": NID}
    assert revealed.headers["cache-control"] == "no-store"

    await as_user(auth_env.conn, auth_env.superadmin_id)
    logged = await fetch_val(
        auth_env.conn,
        "SELECT count(*) FROM hr.sensitive_reveals WHERE employee_id = %s AND field_name = 'nid_enc'",
        (employee,),
    )
    assert logged == 1

    refused = await client.post(f"{base}/reveal", json={"field": "nid"}, headers=manager)
    assert refused.status_code == 403, refused.text
    assert refused.json()["error"]["code"] == "not_permitted"
    assert NID not in refused.text
    no_set = await client.put(f"{base}/nid", json={"value": NID}, headers=manager)
    assert no_set.status_code == 403

    await as_user(auth_env.conn, auth_env.superadmin_id)
    assert (
        await fetch_val(
            auth_env.conn,
            "SELECT count(*) FROM hr.sensitive_reveals WHERE employee_id = %s AND field_name = 'nid_enc'",
            (employee,),
        )
        == 1
    )

    assert log_lines, "the request log should have captured lines"
    for line in log_lines:
        assert NID not in line
        assert TEST_ENC_KEY not in line
