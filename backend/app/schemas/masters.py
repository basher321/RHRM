"""Request models of the master-list and pay-scale APIs (spec 32 G).

The nine simple masters share one generic body: their editable fields and types are
declared in app/services/masters.py, which checks every value.
"""

import uuid
from datetime import date
from typing import Any

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.common import CODE_PATTERN


class MasterPatch(BaseModel):
    """{"version": ..., <field>: <value>, ...}; the extra fields are checked by the service."""

    model_config = ConfigDict(extra="allow")

    version: str = Field(min_length=1, max_length=64)


class MasterCreateArgs(BaseModel):
    master: str
    values: dict[str, Any]


class MasterUpdateArgs(BaseModel):
    master: str
    id: uuid.UUID
    version: str
    changes: dict[str, Any]


class MasterStatusArgs(BaseModel):
    master: str
    id: uuid.UUID
    version: str


class MasterDeactivate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    version: str = Field(min_length=1, max_length=64)


class PayGradeIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    grade_no: int = Field(ge=1, le=20)
    start_basic_poisha: int = Field(gt=0)
    max_basic_poisha: int = Field(gt=0)


class PayScaleCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    scale_code: str = Field(pattern=CODE_PATTERN, max_length=40)
    name_en: str = Field(min_length=1, max_length=200)
    effective_from: date
    effective_to: date | None = None
    annual_increment_bps: int = Field(ge=0, le=5000)
    step_rounding_poisha: int = Field(gt=0)
    is_current: bool = False
    grades: list[PayGradeIn] = Field(min_length=1, max_length=20)


class GenerateStepsArgs(BaseModel):
    pay_grade_id: uuid.UUID
