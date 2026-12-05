"""Request and response models of /api/v1/auth and /api/v1/users (spec 31).

Password fields are capped at 256 characters so that argon2 is never asked to hash an
oversized input. No response model has a password or password hash field.
"""

import uuid
from datetime import datetime

from pydantic import BaseModel, Field

MAX_PASSWORD_LENGTH = 256


class LoginRequest(BaseModel):
    username: str = Field(min_length=1, max_length=100)
    password: str = Field(min_length=1, max_length=MAX_PASSWORD_LENGTH)


class UserSummary(BaseModel):
    id: uuid.UUID
    username: str
    display_name: str


class LoginResponse(BaseModel):
    user: UserSummary
    must_change_password: bool
    password_expired: bool
    csrf_token: str
    # Only for 'X-Client-Type: api' requests; browsers never receive it in the body.
    token: str | None = None


class RoleOut(BaseModel):
    code: str
    name: str
    scope_kind: str
    scope_office_name: str | None


class MenuItemOut(BaseModel):
    menu_code: str
    parent_code: str | None
    label_en: str
    label_bn: str | None
    route: str | None
    sort_order: int


class MeUser(UserSummary):
    email: str | None
    home_office_id: uuid.UUID | None


class MeResponse(BaseModel):
    user: MeUser
    roles: list[RoleOut]
    # {resource_code: [actions]}, actions from view, create, edit, approve, export.
    permissions: dict[str, list[str]]
    menu: list[MenuItemOut]
    must_change_password: bool
    password_expired: bool
    idle_expires_at: datetime
    absolute_expires_at: datetime
    # CSRF token for the cookie session (None for Bearer clients).
    csrf_token: str | None = None


class SessionInfo(BaseModel):
    idle_expires_at: datetime
    absolute_expires_at: datetime
    seconds_left: int


class ChangePasswordRequest(BaseModel):
    current_password: str = Field(min_length=1, max_length=MAX_PASSWORD_LENGTH)
    new_password: str = Field(min_length=1, max_length=MAX_PASSWORD_LENGTH)


class TemporaryPasswordResponse(BaseModel):
    temporary_password: str
