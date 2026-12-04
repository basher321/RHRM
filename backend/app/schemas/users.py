"""Request models of the user administration API (spec 32 H)."""

import uuid
from datetime import date
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

from app.schemas.common import Versioned

ScopeKind = Literal["all_offices", "office_tree", "own_office", "own_record"]


class UserCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    username: str = Field(pattern=r"^[a-z0-9._-]{3,40}$")
    display_name: str = Field(min_length=1, max_length=200)
    email: str | None = Field(default=None, max_length=200)
    home_office_id: uuid.UUID | None = None
    employee_id: uuid.UUID | None = None


class UserPatch(Versioned):
    """status 'disabled' ends the user's sessions; reset and unlock are in /api/v1/users."""

    display_name: str | None = Field(default=None, min_length=1, max_length=200)
    email: str | None = Field(default=None, max_length=200)
    home_office_id: uuid.UUID | None = None
    employee_id: uuid.UUID | None = None
    status: Literal["active", "disabled"] | None = None
    # Single sign-on (spec 42 E): 'sso' or 'both' needs sso_subject 'domain\user'.
    auth_source: Literal["local", "sso", "both"] | None = None
    sso_subject: str | None = Field(default=None, pattern=r"^[A-Za-z0-9._-]{1,64}\\[A-Za-z0-9._$-]{1,104}$")

    @field_validator("sso_subject")
    @classmethod
    def _lower_subject(cls, value: str | None) -> str | None:
        return value.lower() if value is not None else None


class RoleAssign(BaseModel):
    model_config = ConfigDict(extra="forbid")

    role_id: uuid.UUID
    scope_kind: ScopeKind
    scope_office_id: uuid.UUID | None = None
    valid_from: date | None = None
    valid_to: date | None = None


class RoleAssignArgs(RoleAssign):
    user_id: uuid.UUID


class UserRoleEnd(Versioned):
    valid_to: date


class EndRoleArgs(BaseModel):
    id: uuid.UUID
    version: str
    valid_to: date
