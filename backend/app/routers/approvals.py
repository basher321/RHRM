"""Maker-checker: /api/v1/approvals and /api/v1/admin/approval-rules (spec 32 F).

The inbox lists other users' pending requests the current user may decide; the
decision itself is checked again in app/approvals.py and by the database guard.
"""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request, Response
from fastapi.responses import JSONResponse

from app import approvals
from app.approvals import run_or_request
from app.listing import run_list
from app.schemas.approvals import ApproveBody, RejectBody, RuleCreate, RulePatch
from app.schemas.common import UpdateArgs, changes_of
from app.security.deps import AuthContext, CurrentUserDep, require
from app.services import approvals as requests

router = APIRouter(prefix="/api/v1", tags=["approvals"])

UsersView = Annotated[AuthContext, Depends(require("users_roles", "view"))]
UsersCreate = Annotated[AuthContext, Depends(require("users_roles", "create"))]
UsersEdit = Annotated[AuthContext, Depends(require("users_roles", "edit"))]


@router.get("/approvals/inbox")
async def inbox(request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    """List pattern; fields resource, action, status, maker, office, created."""
    return await run_list(auth.conn, requests.REQUESTS, request.query_params, requests.INBOX_WHERE)


@router.get("/approvals/mine")
async def mine(request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    """The current user's own requests, any status."""
    return await run_list(auth.conn, requests.REQUESTS, request.query_params, requests.MINE_WHERE)


@router.post("/approvals/{request_id}/approve")
async def approve(
    request_id: uuid.UUID, auth: CurrentUserDep, response: Response, body: ApproveBody | None = None
) -> dict[str, Any]:
    """Applies the change as the checker, in the same transaction as the decision. If the
    change fails, both are rolled back: the error is returned and the request stays pending."""
    response.headers["Cache-Control"] = "no-store"  # a user creation returns its temporary password
    return await approvals.approve(auth, request_id, body.note if body else None)


@router.post("/approvals/{request_id}/reject")
async def reject(request_id: uuid.UUID, body: RejectBody, auth: CurrentUserDep) -> dict[str, Any]:
    return await approvals.reject(auth, request_id, body.note)


@router.post("/approvals/{request_id}/cancel")
async def cancel(request_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    """Maker only."""
    return await approvals.cancel(auth, request_id)


@router.get("/admin/approval-rules")
async def list_rules(request: Request, auth: UsersView) -> dict[str, Any]:
    return await run_list(auth.conn, requests.RULES, request.query_params)


@router.post("/admin/approval-rules", status_code=201, response_model=None)
async def create_rule(body: RuleCreate, auth: UsersEdit) -> JSONResponse:
    return await run_or_request(auth, "users_roles", "create", "rules.create", body, status_code=201)


@router.patch("/admin/approval-rules/{rule_id}", response_model=None)
async def update_rule(rule_id: uuid.UUID, body: RulePatch, auth: UsersEdit) -> JSONResponse:
    args = UpdateArgs(id=rule_id, version=body.version, changes=changes_of(body))
    return await run_or_request(auth, "users_roles", "edit", "rules.update", args, record_id=rule_id)
