"""Request models of the approval inbox and approval rules (spec 32 F)."""

from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.common import Versioned


class ApproveBody(BaseModel):
    model_config = ConfigDict(extra="forbid")

    note: str | None = Field(default=None, max_length=1000)


class RejectBody(BaseModel):
    model_config = ConfigDict(extra="forbid")

    note: str = Field(min_length=1, max_length=1000)


class RuleCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    resource_code: str = Field(min_length=1, max_length=60)
    action: Literal["create", "edit", "deactivate"]
    approver_role_code: str = Field(min_length=1, max_length=60)
    requires_approval: bool = True
    max_amount_poisha: int | None = Field(default=None, ge=0)


class RulePatch(Versioned):
    requires_approval: bool | None = None
    max_amount_poisha: int | None = Field(default=None, ge=0)
