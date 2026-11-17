"""Health, readiness and version endpoints under /api/v1."""

import logging
from typing import Annotated

import psycopg
from fastapi import APIRouter, Depends, Request
from starlette.responses import JSONResponse

from app.config import Settings
from app.context import CtxDep
from app.db import DbDep, fetch_all, fetch_val

router = APIRouter(prefix="/api/v1", tags=["health"])
log = logging.getLogger("rakub.health")


def migration_files(settings: Settings) -> list[str]:
    """File names of every migration in <db_dir>/migrations, in order."""
    return sorted(path.name for path in (settings.db_dir / "migrations").glob("*.sql"))


def get_expected_migrations(request: Request) -> list[str]:
    return migration_files(request.app.state.settings)


ExpectedMigrations = Annotated[list[str], Depends(get_expected_migrations)]


@router.get("/health")
async def health(request: Request) -> dict[str, str]:
    """Liveness: no database call."""
    return {"status": "ok", "version": request.app.state.settings.app_version}


@router.get("/health/ready", response_model=None)
async def ready(ctx: CtxDep, db: DbDep, expected: ExpectedMigrations) -> JSONResponse:
    """Readiness: the pool can run SELECT 1 and every migration file has been applied."""
    try:
        async with db.transaction(ctx) as conn:
            await fetch_val(conn, "SELECT 1")
            rows = await fetch_all(conn, "SELECT filename FROM hr.schema_migrations")
    except psycopg.OperationalError:
        log.warning("database unavailable", extra={"request_id": ctx.request_id})
        return JSONResponse({"status": "not_ready", "reason": "database unavailable"}, status_code=503)

    applied = {row["filename"] for row in rows}
    missing = [name for name in expected if name not in applied]
    if missing:
        body = {
            "status": "not_ready",
            "migrations": len(expected) - len(missing),
            "missing_migrations": missing,
        }
        return JSONResponse(body, status_code=503)
    return JSONResponse({"status": "ready", "migrations": len(expected)})


@router.get("/version")
async def version(request: Request) -> dict[str, str]:
    settings: Settings = request.app.state.settings
    return {"version": settings.app_version, "env": settings.env}
