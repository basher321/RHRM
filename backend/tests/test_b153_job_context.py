"""b153: a job's changes appear in audit.log under svc_scheduler."""

from typing import Any

from app.db import fetch_val
from app.jobs.definitions import JobContext
from app.jobs.registry import JobDef, Schedule
from app.jobs.runner import run_job, service_user_id
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import make_employee
from tests.test_b151_job_lock import shared_connect


async def test_job_context(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B153")
    employee = await make_employee(auth_env, "B153-1", offices["branch_a"], "Job Context")

    async def touch(ctx: JobContext) -> dict[str, Any]:
        await ctx.conn.execute("UPDATE hr.employees SET file_post_code = '0002' WHERE id = %s", (employee,))
        return {"rows": 1}

    job = JobDef("b153_touch", "test", Schedule("daily", 0, 0), touch)
    outcome = await run_job(job, shared_connect(auth_env))
    assert outcome.status == "ok", outcome.error

    svc = await service_user_id(auth_env.conn)
    await as_user(auth_env.conn, auth_env.superadmin_id)
    who = await fetch_val(
        auth_env.conn,
        "SELECT user_id FROM audit.log WHERE row_id = %s AND action ILIKE 'update%%'"
        " AND table_name LIKE '%%employees' ORDER BY id DESC LIMIT 1",
        (employee,),
    )
    assert who == svc
    starter = await fetch_val(
        auth_env.conn, "SELECT user_id FROM hr.job_runs WHERE id = %s", (outcome.run_id,)
    )
    assert starter == svc
