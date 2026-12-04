"""b150: a file whose expiry has passed answers 410 on download; another user's file is not
found; a run still queued is 409."""

from tests.conftest import AuthEnv, as_user
from tests.test_b35_list_search import hr_headers
from tests.test_b137_catalogue import finished, queue_file, report_env


async def test_expiry(auth_env: AuthEnv) -> None:
    offices, headers = await report_env(auth_env, "B150")
    client = auth_env.client
    params = {"office": str(offices["division"])}

    queued = await queue_file(auth_env, headers, "csv", params)
    r = await client.get(f"/api/v1/report-runs/{queued}/file", headers=headers)
    assert r.status_code == 409

    # Retention 0 days: the file expires as soon as it is written.
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "UPDATE hr.system_parameters SET param_value = '0' WHERE param_key = 'report_file_retention_days'"
    )
    run_id = await queue_file(auth_env, headers, "csv", params)
    run = await finished(auth_env, headers, run_id)
    assert run["status"] == "done" and run["expires_at"] is not None
    r = await client.get(f"/api/v1/report-runs/{run_id}/file", headers=headers)
    assert r.status_code == 410, r.text

    other = await hr_headers(auth_env, "b150_other", {"employee_records": ("view",)})
    r = await client.get(f"/api/v1/report-runs/{queued}/file", headers=other)
    assert r.status_code == 404

    r = await client.get("/api/v1/report-runs", headers=headers)
    assert {x["id"] for x in r.json()["items"]} >= {queued, run_id}
