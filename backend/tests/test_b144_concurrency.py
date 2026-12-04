"""b144: six runs queued together all finish, and no more than report_workers run at once."""

from tests.conftest import AuthEnv
from tests.test_b137_catalogue import finished, queue_file, report_env


async def test_concurrency(auth_env: AuthEnv) -> None:
    offices, headers = await report_env(auth_env, "B144")
    runner = auth_env.app.state.reports
    runner.peak = 0
    params = {"office": str(offices["division"])}
    runs = [
        await queue_file(auth_env, headers, fmt, params)
        for fmt in ("pdf", "pdf", "pdf", "xlsx", "docx", "pdf")
    ]
    await runner.drain()
    for run_id in runs:
        assert (await finished(auth_env, headers, run_id))["status"] == "done"
    assert 1 <= runner.peak <= auth_env.app.state.settings.report_workers
    assert runner.active == 0
