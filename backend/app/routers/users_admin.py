"""Administrator actions on users: /api/v1/users (spec 31 G). User and role management
screens come in step 32; this step has only reset-password and unlock.

Both need users_roles 'edit'. The database functions also check that the target user's
home office is in the caller's scope (and that only a super_admin touches a system
user), answering 403 'forbidden' otherwise.
"""

import uuid
from typing import Annotated, LiteralString

from fastapi import APIRouter, Depends, Response
from starlette.concurrency import run_in_threadpool

from app.db import fetch_val
from app.schemas.auth import TemporaryPasswordResponse
from app.security.deps import AuthContext, require
from app.security.passwords import generate_temporary, hash_password

router = APIRouter(prefix="/api/v1/users", tags=["users"])

UsersEditDep = Annotated[AuthContext, Depends(require("users_roles", "edit"))]

_USERNAME: LiteralString = "SELECT username FROM hr.app_users WHERE id = %s"
_MIN_LENGTH: LiteralString = "SELECT hr.param('password_min_length')::int"
_RESET: LiteralString = "SELECT hr.admin_reset_password(%s, %s)"
_UNLOCK: LiteralString = "SELECT hr.admin_unlock_user(%s)"


@router.post("/{user_id}/reset-password", response_model=TemporaryPasswordResponse)
async def reset_password(
    user_id: uuid.UUID, auth: UsersEditDep, response: Response
) -> TemporaryPasswordResponse:
    """Sets a temporary password, returned once in this response and never stored or
    logged in plain form. The user must change it at the next sign-in."""
    # Invisible users (outside the caller's scope) give '' here; the reset below refuses them.
    username = await fetch_val(auth.conn, _USERNAME, (user_id,)) or ""
    min_length = int(await fetch_val(auth.conn, _MIN_LENGTH))
    temporary = generate_temporary(username, min_length)
    temp_hash = await run_in_threadpool(hash_password, temporary)
    await auth.conn.execute(_RESET, (user_id, temp_hash))
    response.headers["Cache-Control"] = "no-store"
    return TemporaryPasswordResponse(temporary_password=temporary)


@router.post("/{user_id}/unlock", status_code=204)
async def unlock(user_id: uuid.UUID, auth: UsersEditDep) -> Response:
    await auth.conn.execute(_UNLOCK, (user_id,))
    return Response(status_code=204)
