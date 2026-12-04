"""b156: expired report files are removed from a temporary file store and their
storage_key cleared; unexpired ones stay.

The job is pointed at a copy of the two test files in a temporary folder, so it can never
touch any other stored report file."""

import shutil
from pathlib import Path

from app.db import fetch_one
from app.jobs.runner import run_job
from tests.conftest import AuthEnv, as_user
from tests.test_b137_catalogue import finished, queue_file, report_env
from tests.test_b151_job_lock import shared_connect


async def _key(env: AuthEnv, run_id: str) -> str | None:
    await as_user(env.conn, env.superadmin_id)
    row = await fetch_one(env.conn, "SELECT storage_key FROM hr.report_runs WHERE id = %s", (run_id,))
    assert row is not None
    return row["storage_key"]


async def test_cleanup(auth_env: AuthEnv, tmp_path: Path) -> None:
    offices, headers = await report_env(auth_env, "B156")
    params = {"office": str(offices["division"])}

    kept = await queue_file(auth_env, headers, "csv", params)
    assert (await finished(auth_env, headers, kept))["status"] == "done"
    await as_user(auth_env.conn, auth_env.superadmin_id)
    await auth_env.conn.execute(
        "UPDATE hr.system_parameters SET param_value = '0' WHERE param_key = 'report_file_retention_days'"
    )
    expired = await queue_file(auth_env, headers, "csv", params)
    assert (await finished(auth_env, headers, expired))["status"] == "done"

    store: Path = auth_env.app.state.file_store
    keys = {run: await _key(auth_env, run) for run in (kept, expired)}
    for key in keys.values():
        assert key is not None
        (tmp_path / key).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(store / key, tmp_path / key)

    outcome = await run_job("cleanup", shared_connect(auth_env), file_store=tmp_path)
    assert outcome.status == "ok", outcome.error
    assert outcome.result is not None and outcome.result["files_removed"] >= 1

    assert not (tmp_path / str(keys[expired])).exists()
    assert await _key(auth_env, expired) is None
    assert (tmp_path / str(keys[kept])).is_file()
    assert await _key(auth_env, kept) == keys[kept]
