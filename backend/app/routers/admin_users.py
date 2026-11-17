"""User administration: /api/v1/admin/users, /api/v1/admin/user-roles (spec 32 H).
Resource 'users_roles'. Reset password and unlock stay in /api/v1/users (step 31)."""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request
from fastapi.responses import JSONResponse

from app.approvals import run_or_request
from app.listing import run_list
from app.schemas.common import UpdateArgs, changes_of
from app.schemas.users import EndRoleArgs, RoleAssign, RoleAssignArgs, UserCreate, UserPatch, UserRoleEnd
from app.security.deps import AuthContext, require
from app.services import users

router = APIRouter(prefix="/api/v1/admin", tags=["admin: users"])

UsersView = Annotated[AuthContext, Depends(require("users_roles", "view"))]
UsersCreate = Annotated[AuthContext, Depends(require("users_roles", "create"))]
UsersEdit = Annotated[AuthContext, Depends(require("users_roles", "edit"))]

NO_STORE = {"Cache-Control": "no-store"}


@router.get("/users")
async def list_users(request: Request, auth: UsersView) -> dict[str, Any]:
    """List pattern over hr.v_users_with_roles; fields username, name, status, office,
    system, last_login."""
    return await run_list(auth.conn, users.USERS, request.query_params)


@router.get("/users/{user_id}")
async def get_user(user_id: uuid.UUID, auth: UsersView) -> dict[str, Any]:
    return await users.get_user(auth.conn, user_id)


@router.post("/users", status_code=201, response_model=None)
async def create_user(body: UserCreate, auth: UsersCreate) -> JSONResponse:
    """Creates the user with a temporary password, returned once in this response
    (must_change_password = true). The database refuses a home office outside the
    caller's scope (403)."""
    response = await run_or_request(
        auth, "users_roles", "create", "users.create", body, office_id=body.home_office_id, status_code=201
    )
    response.headers.update(NO_STORE)
    return response


@router.patch("/users/{user_id}", response_model=None)
async def update_user(user_id: uuid.UUID, body: UserPatch, auth: UsersEdit) -> JSONResponse:
    """status 'disabled' ends the user's sessions."""
    args = UpdateArgs(id=user_id, version=body.version, changes=changes_of(body))
    action = "deactivate" if args.changes.get("status") == "disabled" else "edit"
    return await run_or_request(
        auth,
        "users_roles",
        action,
        "users.update",
        args,
        record_id=user_id,
        office_id=await users.home_office(auth.conn, user_id),
    )


@router.get("/users/{user_id}/roles")
async def list_user_roles(user_id: uuid.UUID, request: Request, auth: UsersView) -> dict[str, Any]:
    """List pattern; fields role, scope, current, valid_from."""
    await users.get_user(auth.conn, user_id)
    return await run_list(auth.conn, users.USER_ROLES, request.query_params, users.user_filter(user_id))


@router.post("/users/{user_id}/roles", status_code=201, response_model=None)
async def assign_role(user_id: uuid.UUID, body: RoleAssign, auth: UsersEdit) -> JSONResponse:
    """The database refuses a role the caller does not hold or a scope wider than theirs,
    unless the caller is super_admin (403)."""
    args = RoleAssignArgs(user_id=user_id, **body.model_dump())
    return await run_or_request(
        auth,
        "users_roles",
        "edit",
        "users.assign_role",
        args,
        record_id=user_id,
        office_id=await users.home_office(auth.conn, user_id),
        status_code=201,
    )


@router.patch("/user-roles/{assignment_id}", response_model=None)
async def end_role(assignment_id: uuid.UUID, body: UserRoleEnd, auth: UsersEdit) -> JSONResponse:
    """Ends an assignment by setting valid_to (rows are never deleted)."""
    args = EndRoleArgs(id=assignment_id, version=body.version, valid_to=body.valid_to)
    return await run_or_request(auth, "users_roles", "edit", "users.end_role", args, record_id=assignment_id)
