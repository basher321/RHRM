"""The FastAPI application.

Start it with backend/tools/dev.ps1 (uvicorn, factory create_app). Middleware, from the
outside in: request context and logging -> XML rendering -> HTTPS check (production)
-> CORS -> CSRF check (cookie-authenticated writes) -> routes, with the error handlers
inside.
"""

from collections.abc import AsyncIterator
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from starlette.datastructures import Headers
from starlette.requests import Request
from starlette.types import ASGIApp, Receive, Scope, Send

from app.config import Settings, load_settings
from app.context import RequestContextMiddleware
from app.db import Database
from app.errors import error_response, register_error_handlers
from app.files import check_store
from app.logging_setup import setup_logging
from app.renderers import XmlRendererMiddleware
from app.routers import (
    admin_masters,
    admin_menus,
    admin_org,
    admin_params,
    admin_roles,
    admin_users,
    approvals,
    audit,
    auth,
    documents,
    employee_background,
    employees,
    health,
    lookups,
    me_employee,
    users_admin,
)
from app.security import passwords
from app.security.csrf import CsrfMiddleware


class HttpsRequiredMiddleware:
    """In production, requests that did not arrive over HTTPS get 400 'https_required'.

    TLS is terminated by the web server in front (IIS or nginx), which sets
    X-Forwarded-Proto.
    """

    def __init__(self, app: ASGIApp) -> None:
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] == "http":
            proto = Headers(scope=scope).get("x-forwarded-proto", "").split(",")[0].strip().lower()
            if proto != "https":
                response = error_response(
                    Request(scope), 400, "https_required", "HTTPS is required for this service."
                )
                await response(scope, receive, send)
                return
        await self.app(scope, receive, send)


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or load_settings()
    setup_logging(settings.log_level)
    passwords.configure(settings.argon2_time_cost, settings.argon2_memory_cost, settings.argon2_parallelism)
    # Spec 33: the document store must exist outside the project and be writable; a
    # FileStoreError here stops the start with a message that says what to fix.
    file_store = check_store(settings)

    @asynccontextmanager
    async def lifespan(app: FastAPI) -> AsyncIterator[None]:
        db = Database(settings)
        await db.open()
        app.state.db = db
        try:
            yield
        finally:
            await db.close()

    development = settings.env == "development"
    app = FastAPI(
        title="RAKUB HR Payroll API",
        version=settings.app_version,
        lifespan=lifespan,
        docs_url="/api/docs" if development else None,
        redoc_url=None,
        openapi_url="/api/openapi.json" if development else None,
    )
    app.state.settings = settings
    app.state.file_store = file_store

    register_error_handlers(app)
    app.include_router(health.router)
    app.include_router(auth.router)
    app.include_router(users_admin.router)
    # Administration APIs (spec 32).
    app.include_router(admin_org.router)
    app.include_router(admin_masters.router)
    app.include_router(admin_users.router)
    app.include_router(admin_roles.router)
    app.include_router(admin_menus.router)
    app.include_router(admin_params.router)
    app.include_router(approvals.router)
    app.include_router(audit.router)
    # Employee APIs (spec 33). employees before employee_background and documents.
    app.include_router(employees.router)
    app.include_router(employee_background.router)
    app.include_router(documents.router)
    app.include_router(lookups.router)
    app.include_router(me_employee.router)

    # add_middleware puts each new middleware outside the previous one.
    app.add_middleware(CsrfMiddleware, secret=settings.session_secret, cookie_name=settings.cookie_name)
    app.add_middleware(
        CORSMiddleware,
        allow_origins=settings.cors_origins,
        allow_credentials=True,
        allow_methods=["*"],
        allow_headers=["*"],
        expose_headers=["X-Request-ID"],
    )
    if settings.env == "production" and settings.require_https:
        app.add_middleware(HttpsRequiredMiddleware)
    app.add_middleware(XmlRendererMiddleware)
    app.add_middleware(RequestContextMiddleware)
    return app
