"""b155: POST /ops/jobs/attendance/run by an admin records a manual run (the admin as the
starter); a user without audit_trail edit gets 403. GET /ops/jobs lists every job."""

from app.db import fetch_one
from app.jobs.registry import JOBS
from tests.conftest import SUPER_ADMIN, AuthEnv, as_user, user_headers
from tests.test_b35_list_search import hr_headers

PASSWORD = "Ops-Test-Pass-2026"


async def test_manual_run(auth_env: AuthEnv) -> None:
    client = auth_env.client
    admin = await user_headers(auth_env, "b155_admin", PASSWORD, SUPER_ADMIN)
    viewer = await hr_headers(auth_env, "b155_viewer", {"audit_trail": ("view",)})

    r = await client.get("/api/v1/ops/jobs", headers=viewer)
    assert r.status_code == 200, r.text
    jobs = {j["job_code"]: j for j in r.json()["items"]}
    assert set(jobs) == set(JOBS)
    assert jobs["attendance"]["schedule"] == "daily 01:00" and jobs["attendance"]["next_run_at"]
    assert jobs["loan_interest"]["enabled"] is False

    r = await client.post("/api/v1/ops/jobs/attendance/run", json={}, headers=viewer)
    assert r.status_code == 403

    r = await client.post("/api/v1/ops/jobs/nope/run", json={}, headers=admin)
    assert r.status_code == 404

    r = await client.post("/api/v1/ops/jobs/attendance/run", json={"date": "2026-11-02"}, headers=admin)
    assert r.status_code == 202, r.text

    await as_user(auth_env.conn, auth_env.superadmin_id)
    row = await fetch_one(
        auth_env.conn,
        "SELECT r.*, u.username FROM hr.job_runs r JOIN hr.app_users u ON u.id = r.user_id"
        " WHERE r.job_code = 'attendance' ORDER BY r.id DESC LIMIT 1",
    )
    assert row is not None
    assert row["triggered_by"] == "manual" and row["username"] == "b155_admin"
    assert row["status"] in ("ok", "failed"), row
    assert row["status"] == "ok", row["error_text"]
    assert row["result"]["date"] == "2026-11-01"

    r = await client.get("/api/v1/ops/job-runs?f.job.eq=attendance", headers=viewer)
    assert r.status_code == 200, r.text
    assert r.json()["items"][0]["id"] == row["id"]
    r = await client.get("/api/v1/ops/backups", headers=viewer)
    assert r.status_code == 200, r.text
