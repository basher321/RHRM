"""b152: a disabled job records 'skipped' and does nothing."""

from app.db import fetch_val
from app.jobs.definitions import JobContext
from app.jobs.registry import JOBS, JobDef
from app.jobs.runner import run_job
from tests.conftest import AuthEnv, as_user
from tests.test_b151_job_lock import job_row, shared_connect


async def test_job_disabled(auth_env: AuthEnv) -> None:
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "UPDATE hr.system_parameters SET param_value = 'false' WHERE param_key = 'job_enabled_attendance'"
    )
    called: list[bool] = []

    async def must_not_run(ctx: JobContext) -> dict[str, object]:
        called.append(True)
        return {}

    job = JobDef("attendance", "test", JOBS["attendance"].schedule, must_not_run)
    outcome = await run_job(job, shared_connect(auth_env))
    assert outcome.status == "skipped" and outcome.result == {"reason": "disabled"}
    assert outcome.exit_code == 0
    assert called == []
    row = await job_row(auth_env, outcome.run_id)
    assert row["status"] == "skipped" and row["job_code"] == "attendance"
    count = await fetch_val(
        auth_env.conn,
        "SELECT count(*) FROM hr.job_runs WHERE job_code = 'attendance' AND id > %s",
        (outcome.run_id,),
    )
    assert count == 0
