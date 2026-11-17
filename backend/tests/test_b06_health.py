"""b06: /health is 200 without a database; /health/ready is 200 when every migration file
is applied and 503 naming a missing file when a fake migration name is added to the
check list. Also the non-functional limits: /health under 20 ms, /health/ready under
200 ms, and 100 concurrent /health/ready requests without errors."""

import asyncio
import statistics
import time

import httpx
from fastapi import FastAPI
from pydantic import SecretStr

from app.config import Settings
from app.main import create_app
from app.routers.health import get_expected_migrations, migration_files

FAKE_MIGRATION = "999_fake_for_b06.sql"


async def _median_seconds(client: httpx.AsyncClient, path: str, runs: int) -> float:
    durations = []
    for _ in range(runs):
        started = time.perf_counter()
        response = await client.get(path)
        durations.append(time.perf_counter() - started)
        assert response.status_code in (200, 503)
    return statistics.median(durations)


async def test_health_without_database(settings: Settings) -> None:
    unreachable = settings.model_copy(
        update={"db_dsn": SecretStr("postgresql://rakub_app@127.0.0.1:9/none?connect_timeout=1")}
    )
    app = create_app(unreachable)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            response = await client.get("/api/v1/health")
            assert response.status_code == 200
            assert response.json() == {"status": "ok", "version": unreachable.app_version}
            assert await _median_seconds(client, "/api/v1/health", 20) < 0.020


async def test_ready_when_migrations_match(settings: Settings, client: httpx.AsyncClient) -> None:
    response = await client.get("/api/v1/health/ready")
    assert response.status_code == 200, response.text
    assert response.json() == {"status": "ready", "migrations": len(migration_files(settings))}
    assert await _median_seconds(client, "/api/v1/health/ready", 10) < 0.200


async def test_ready_names_a_missing_migration(
    settings: Settings, app: FastAPI, client: httpx.AsyncClient
) -> None:
    app.dependency_overrides[get_expected_migrations] = lambda: [*migration_files(settings), FAKE_MIGRATION]
    try:
        response = await client.get("/api/v1/health/ready")
    finally:
        app.dependency_overrides.clear()
    assert response.status_code == 503
    body = response.json()
    assert body["status"] == "not_ready"
    assert FAKE_MIGRATION in body["missing_migrations"]


async def test_ready_under_100_concurrent_requests(settings: Settings) -> None:
    pooled = settings.model_copy(update={"db_pool_min": 2, "db_pool_max": 20})
    app = create_app(pooled)
    async with app.router.lifespan_context(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            responses = await asyncio.gather(*(client.get("/api/v1/health/ready") for _ in range(100)))
    statuses = {r.status_code for r in responses}
    assert statuses == {200}, f"statuses seen: {sorted(statuses)}"
