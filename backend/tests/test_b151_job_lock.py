"""b151: two runs of the same job at once - one runs, the other is recorded 'skipped'.

The other run is simulated by a second database connection holding the job's advisory
lock. This module also holds the job helpers used by b152-b156."""

from collections.abc import AsyncIterator, Callable
from contextlib import AbstractAsyncContextManager, asynccontextmanager
from typing import Any

from psycopg import AsyncConnection

from app.db import fetch_one
from app.jobs.runner import LOCK_CLASS, run_job
from tests.conftest import AuthEnv, as_user


def shared_connect(env: AuthEnv) -> Callable[[], AbstractAsyncContextManager[AsyncConnection[Any]]]:
    """The runner's connection = the test's rolled-back connection (transactions become
    savepoints), so job runs leave nothing behind."""

    @asynccontextmanager
    async def connect() -> AsyncIterator[AsyncConnection[Any]]:
        yield env.conn

    return connect


async def job_row(env: AuthEnv, run_id: int) -> dict[str, Any]:
    await as_user(env.conn, env.superadmin_id)
    row = await fetch_one(env.conn, "SELECT * FROM hr.job_runs WHERE id = %s", (run_id,))
    assert row is not None
    return row


async def test_job_lock(auth_env: AuthEnv) -> None:
    connect = shared_connect(auth_env)
    async with auth_env.app.state.db.pool.connection() as other:
        await other.execute("SELECT pg_advisory_lock(%s, hashtext('cleanup'))", (LOCK_CLASS,))
        try:
            skipped = await run_job("cleanup", connect)
        finally:
            await other.execute("SELECT pg_advisory_unlock(%s, hashtext('cleanup'))", (LOCK_CLASS,))
    assert skipped.status == "skipped" and skipped.exit_code == 0
    assert skipped.result == {"reason": "already running"}
    row = await job_row(auth_env, skipped.run_id)
    assert row["status"] == "skipped" and row["finished_at"] is not None

    ran = await run_job("cleanup", connect)
    assert ran.status == "ok", ran.error
    row = await job_row(auth_env, ran.run_id)
    assert row["status"] == "ok" and row["triggered_by"] == "schedule"
    assert set(row["result"]) == {"files_removed", "files_missing", "sessions_ended"}
    # The lock was released: no advisory lock of the job is left on this connection.
    held = await fetch_one(
        auth_env.conn,
        "SELECT count(*) AS n FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid()"
        " AND classid = %s::oid",
        (LOCK_CLASS,),
    )
    assert held is not None and held["n"] == 0
