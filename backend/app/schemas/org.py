"""Request models of the organisation and geography APIs (spec 32 G)."""

import uuid
from datetime import date
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.common import Versioned

OfficeLevel = Literal[
    "head_office", "division", "zone", "branch", "div_audit", "zone_audit", "training_institute", "other"
]


class OfficeCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    office_code: str = Field(min_length=1, max_length=40)
    name_en: str = Field(min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    office_level: OfficeLevel
    parent_id: uuid.UUID | None = None
    geo_district_id: uuid.UUID | None = None
    address_line: str | None = Field(default=None, max_length=500)
    phone: str | None = Field(default=None, max_length=50)
    email: str | None = Field(default=None, max_length=200)
    opened_on: date | None = None


class OfficePatch(Versioned):
    """office_code and office_level never change; closing has its own endpoint."""

    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    parent_id: uuid.UUID | None = None
    geo_district_id: uuid.UUID | None = None
    address_line: str | None = Field(default=None, max_length=500)
    phone: str | None = Field(default=None, max_length=50)
    email: str | None = Field(default=None, max_length=200)
    opened_on: date | None = None


class OfficeClose(Versioned):
    closed_on: date


class CloseArgs(BaseModel):
    id: uuid.UUID
    version: str
    closed_on: date


class DepartmentCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    dept_code: str = Field(min_length=1, max_length=40)
    name_en: str = Field(min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    office_id: uuid.UUID
    parent_department_id: uuid.UUID | None = None


class DepartmentPatch(Versioned):
    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    parent_department_id: uuid.UUID | None = None
    is_active: bool | None = None
