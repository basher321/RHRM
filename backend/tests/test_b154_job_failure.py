"""b154: a job whose database call fails records 'failed' with a short error and exits 1;
its work is rolled back."""

from typing import Any

from app.db import fetch_val
from app.jobs.definitions import JobContext
from app.jobs.registry import JobDef, Schedule
from app.jobs.runner import ERROR_MAX, run_job
from tests.conftest import AuthEnv, as_user, make_offices
from tests.test_b35_list_search import make_employee
from tests.test_b151_job_lock import job_row, shared_connect


async def test_job_failure(auth_env: AuthEnv) -> None:
    offices = await make_offices(auth_env, "B154")
    employee = await make_employee(auth_env, "B154-1", offices["branch_a"], "Job Failure")

    async def broken(ctx: JobContext) -> dict[str, Any]:
        await ctx.conn.execute("UPDATE hr.employees SET file_post_code = '0009' WHERE id = %s", (employee,))
        await ctx.conn.execute("SELECT 1 / 0")
        return {}

    outcome = await run_job(
        JobDef("b154_broken", "test", Schedule("daily", 0, 0), broken), shared_connect(auth_env)
    )
    assert outcome.status == "failed" and outcome.exit_code == 1
    assert outcome.error is not None and outcome.error.startswith("DivisionByZero")
    assert len(outcome.error) <= ERROR_MAX

    row = await job_row(auth_env, outcome.run_id)
    assert row["status"] == "failed" and row["error_text"].startswith("DivisionByZero")
    assert row["finished_at"] is not None
    await as_user(auth_env.conn, auth_env.superadmin_id)
    code = await fetch_val(
        auth_env.conn, "SELECT file_post_code FROM hr.employees WHERE id = %s", (employee,)
    )
    assert code == "0001"


def test_cli_exit_code(monkeypatch: Any) -> None:
    """The command line returns the outcome's exit code (1 for failed)."""
    from app.jobs import __main__ as cli
    from app.jobs.runner import JobOutcome

    async def fake_main(args: Any) -> int:
        return JobOutcome("health", 1, "failed", None, "x").exit_code

    monkeypatch.setattr(cli, "_main", fake_main)
    assert cli.main(["health"]) == 1
