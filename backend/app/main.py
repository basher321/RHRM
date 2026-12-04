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

from app import dev_defaults
from app.config import Settings, load_settings
from app.context import RequestContextMiddleware
from app.db import Database
from app.errors import error_response, register_error_handlers
from app.files import check_store
from app.logging_setup import setup_logging
from app.renderers import XmlRendererMiddleware
from app.reporting.runner import ReportRunner
from app.routers import (
    adhoc,
    admin_masters,
    admin_menus,
    admin_org,
    admin_params,
    admin_roles,
    admin_users,
    approvals,
    attendance,
    attendance_setup,
    audit,
    auth,
    bonuses,
    company,
    data_upload,
    device_push,
    documents,
    employee_background,
    employees,
    health,
    income_tax,
    leave,
    letters,
    lookups,
    me_attendance,
    me_employee,
    me_leave,
    me_payslips,
    me_ta_bills,
    me_tax,
    ops,
    orders,
    pay_fixation,
    pay_runs,
    payroll_setup,
    receivables_payables,
    registers,
    reports,
    salary_reports,
    ta_bills,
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
    if settings is None:
        # On a developer machine, missing required settings get development-only values
        # (app/dev_defaults.py); never in production or test.
        dev_defaults.fill_missing()
        settings = load_settings()
    setup_logging(settings.log_level, settings.log_dir, settings.log_keep_days)
    passwords.configure(settings.argon2_time_cost, settings.argon2_memory_cost, settings.argon2_parallelism)
    # Spec 33: the document store must exist outside the project and be writable; a
    # FileStoreError here stops the start with a message that says what to fix.
    file_store = check_store(settings)

    @asynccontextmanager
    async def lifespan(app: FastAPI) -> AsyncIterator[None]:
        db = Database(settings)
        await db.open()
        app.state.db = db
        # Report files (spec 41): the background runner works as each requesting user.
        reports = ReportRunner(lambda: app.state.db, settings, file_store)
        app.state.reports = reports
        if settings.env != "test":
            await reports.startup()
        try:
            yield
        finally:
            await reports.shutdown()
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
    app.include_router(data_upload.router)
    app.include_router(employee_background.router)
    app.include_router(documents.router)
    app.include_router(lookups.router)
    app.include_router(me_employee.router)
    # Joining and release (spec 34).
    app.include_router(orders.router)
    # Attendance and leave (spec 36).
    app.include_router(attendance_setup.router)
    app.include_router(attendance.router)
    app.include_router(device_push.router)
    app.include_router(me_attendance.router)
    app.include_router(leave.router)
    app.include_router(me_leave.router)
    # Report Centre first: POST /pay-runs/{id}/bank-file (spec 41) must not be taken by
    # the pay run action route /pay-runs/{id}/{action}.
    app.include_router(reports.router)
    # Pay fixation and payroll engine (spec 39).
    app.include_router(pay_fixation.router)
    app.include_router(payroll_setup.router)
    app.include_router(pay_runs.router)
    app.include_router(receivables_payables.router)
    app.include_router(me_payslips.router)
    # Salary statement, T.A. bills, bonuses and income tax (spec 40).
    app.include_router(salary_reports.router)
    app.include_router(ta_bills.router)
    app.include_router(me_ta_bills.router)
    app.include_router(bonuses.router)
    app.include_router(income_tax.router)
    app.include_router(me_tax.router)
    # Report output, letters, bank file and the ad-hoc builder (spec 41).
    app.include_router(letters.router)
    app.include_router(adhoc.router)
    # Company profile, signatures and seals (spec 911).
    app.include_router(company.router)
    # Scheduled jobs and backups (spec 42).
    app.include_router(ops.router)
    # Generic registers for the remaining design screens (spec 35).
    app.include_router(registers.router)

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
