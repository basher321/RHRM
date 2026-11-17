"""Audit trail, read-only: /api/v1/audit (spec 32 I). Resource 'audit_trail' 'view'."""

from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request

from app.listing import run_list
from app.security.deps import AuthContext, require
from app.services import audit

router = APIRouter(prefix="/api/v1/audit", tags=["audit"])

AuditView = Annotated[AuthContext, Depends(require("audit_trail", "view"))]


@router.get("/log")
async def audit_log(request: Request, auth: AuditView) -> dict[str, Any]:
    """List pattern over hr.v_audit_log; filters user, username, table_name, row_id,
    action, occurred_at (e.g. f.occurred_at.between=2026-01-01,2026-01-31, Dhaka days)."""
    return await run_list(auth.conn, audit.AUDIT_LOG, request.query_params)


@router.get("/login-attempts")
async def login_attempts(request: Request, auth: AuditView) -> dict[str, Any]:
    return await run_list(auth.conn, audit.LOGIN_ATTEMPTS, request.query_params)


@router.get("/sensitive-reveals")
async def sensitive_reveals(request: Request, auth: AuditView) -> dict[str, Any]:
    return await run_list(auth.conn, audit.SENSITIVE_REVEALS, request.query_params)
