"""b114: a bank account is saved encrypted; the response, the list and the logs show only
the last 4 digits; a new account from a later date ends the old one."""

import json

from app.db import fetch_val
from tests.conftest import AuthEnv, as_user
from tests.test_b73_device_push import staff
from tests.test_b111_fixation import pay_env

NUMBER = "0201234567891"


async def test_bank_account(auth_env: AuthEnv, log_lines: list[str]) -> None:
    pe = await pay_env(auth_env, "B114")
    client = auth_env.client
    emp = await staff(auth_env, "B114-1", pe.offices["branch_a"], "B114 Officer")
    url = f"/api/v1/employees/{emp}/bank-accounts"

    r = await client.post(
        url,
        json={
            "bank_name": "Rajshahi Krishi Unnayan Bank",
            "branch_name": "Station Road",
            "account_no": NUMBER,
            "routing_no": "190811111",
            "effective_from": "2020-01-01",
        },
        headers=pe.maker,
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["account_last4"] == "7891"
    assert NUMBER not in json.dumps(body) and "account_no_enc" not in body

    r = await client.post(
        url,
        json={"bank_name": "Sonali Bank", "account_no": "9999000011112222", "effective_from": "2024-07-01"},
        headers=pe.maker,
    )
    assert r.status_code == 201, r.text

    r = await client.get(url, headers=pe.maker)
    assert r.status_code == 200
    items = r.json()
    assert [i["account_last4"] for i in items] == ["2222", "7891"]
    assert items[1]["effective_to"] == "2024-07-01"
    assert NUMBER not in r.text

    # Stored encrypted, not in clear.
    await as_user(auth_env.conn, auth_env.superadmin_id)
    raw = await fetch_val(
        auth_env.conn,
        "SELECT encode(account_no_enc, 'escape') FROM hr.employee_bank_accounts WHERE employee_id = %s"
        " AND account_last4 = '7891'",
        (emp,),
    )
    assert raw and NUMBER not in raw
    assert not any(NUMBER in line for line in log_lines)

    # A bad number is refused by the API.
    r = await client.post(
        url, json={"bank_name": "X", "account_no": "12", "effective_from": "2025-01-01"}, headers=pe.maker
    )
    assert r.status_code == 422
