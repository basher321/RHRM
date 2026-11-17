"""Roles, permission grid and field rules: /api/v1/admin/roles (spec 32 C).
Resource 'users_roles'. See app/services/roles.py for the no-wider-than-own guard."""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request
from fastapi.responses import JSONResponse

from app.approvals import run_or_request
from app.listing import run_list
from app.schemas.common import UpdateArgs, changes_of
from app.schemas.roles import (
    FieldRuleArgs,
    FieldRuleCreate,
    FieldRulePatch,
    FieldRuleUpdateArgs,
    PermissionGrid,
    RoleCreate,
    RolePatch,
    SetPermissionsArgs,
)
from app.security.deps import AuthContext, require
from app.services import roles

router = APIRouter(prefix="/api/v1/admin/roles", tags=["admin: roles"])

UsersView = Annotated[AuthContext, Depends(require("users_roles", "view"))]
UsersCreate = Annotated[AuthContext, Depends(require("users_roles", "create"))]
UsersEdit = Annotated[AuthContext, Depends(require("users_roles", "edit"))]


@router.get("")
async def list_roles(request: Request, auth: UsersView) -> dict[str, Any]:
    """List pattern; fields code, name, active, system."""
    return await run_list(auth.conn, roles.ROLES, request.query_params)


@router.post("", status_code=201, response_model=None)
async def create_role(body: RoleCreate, auth: UsersCreate) -> JSONResponse:
    return await run_or_request(auth, "users_roles", "create", "roles.create", body, status_code=201)


@router.patch("/{role_id}", response_model=None)
async def update_role(role_id: uuid.UUID, body: RolePatch, auth: UsersEdit) -> JSONResponse:
    """System roles: name_en, name_bn and description only."""
    args = UpdateArgs(id=role_id, version=body.version, changes=changes_of(body))
    action = "deactivate" if args.changes.get("is_active") is False else "edit"
    return await run_or_request(auth, "users_roles", action, "roles.update", args, record_id=role_id)


@router.get("/{role_id}/permissions")
async def get_permissions(role_id: uuid.UUID, auth: UsersView) -> dict[str, Any]:
    """Every resource with the role's five flags (false where no row exists)."""
    return await roles.permission_grid(auth.conn, role_id)


@router.put("/{role_id}/permissions", response_model=None)
async def set_permissions(role_id: uuid.UUID, body: PermissionGrid, auth: UsersEdit) -> JSONResponse:
    """Replaces the flags of every resource sent, in one transaction; resources not sent
    keep their rows."""
    args = SetPermissionsArgs(role_id=role_id, items=body.items)
    return await run_or_request(auth, "users_roles", "edit", "roles.set_permissions", args, record_id=role_id)


@router.get("/{role_id}/field-rules")
async def list_field_rules(role_id: uuid.UUID, request: Request, auth: UsersView) -> dict[str, Any]:
    """List pattern; fields resource, field, access, required."""
    await roles.get_role(auth.conn, role_id)
    return await run_list(
        auth.conn, roles.FIELD_RULES, request.query_params, roles.field_rule_filter(role_id)
    )


@router.post("/{role_id}/field-rules", status_code=201, response_model=None)
async def add_field_rule(role_id: uuid.UUID, body: FieldRuleCreate, auth: UsersEdit) -> JSONResponse:
    args = FieldRuleArgs(role_id=role_id, **body.model_dump())
    return await run_or_request(
        auth, "users_roles", "edit", "roles.add_field_rule", args, record_id=role_id, status_code=201
    )


@router.patch("/{role_id}/field-rules/{rule_id}", response_model=None)
async def update_field_rule(
    role_id: uuid.UUID, rule_id: uuid.UUID, body: FieldRulePatch, auth: UsersEdit
) -> JSONResponse:
    args = FieldRuleUpdateArgs(role_id=role_id, id=rule_id, version=body.version, changes=changes_of(body))
    return await run_or_request(
        auth, "users_roles", "edit", "roles.update_field_rule", args, record_id=rule_id
    )
