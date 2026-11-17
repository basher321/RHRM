"""Request models of the roles, permissions and field-rules APIs (spec 32 C)."""

import uuid
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.common import CODE_PATTERN, Versioned


class RoleCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    role_code: str = Field(pattern=CODE_PATTERN, max_length=60)
    name_en: str = Field(min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    description: str | None = Field(default=None, max_length=1000)


class RolePatch(Versioned):
    """System roles: name_en, name_bn and description only."""

    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    description: str | None = Field(default=None, max_length=1000)
    is_active: bool | None = None


class PermissionRow(BaseModel):
    model_config = ConfigDict(extra="forbid")

    resource_code: str = Field(min_length=1, max_length=60)
    can_view: bool = False
    can_create: bool = False
    can_edit: bool = False
    can_approve: bool = False
    can_export: bool = False


class PermissionGrid(BaseModel):
    """The role's new flags for each resource sent; resources not sent keep their rows."""

    model_config = ConfigDict(extra="forbid")

    items: list[PermissionRow] = Field(min_length=1, max_length=200)


class SetPermissionsArgs(BaseModel):
    role_id: uuid.UUID
    items: list[PermissionRow]


FieldAccessLevel = Literal["hidden", "read", "edit"]


class FieldRuleCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    resource_code: str = Field(min_length=1, max_length=60)
    field_name: str = Field(min_length=1, max_length=100)
    access: FieldAccessLevel
    is_required: bool = False


class FieldRuleArgs(FieldRuleCreate):
    role_id: uuid.UUID


class FieldRulePatch(Versioned):
    access: FieldAccessLevel | None = None
    is_required: bool | None = None


class FieldRuleUpdateArgs(BaseModel):
    role_id: uuid.UUID
    id: uuid.UUID
    version: str
    changes: dict[str, object]
