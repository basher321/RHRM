"""Request bodies of the pay fixation and payroll API (spec 39) that are not plain register
records."""

import uuid
from datetime import date
from typing import Any

from pydantic import BaseModel, ConfigDict, Field


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class ProposeInitial(_Strict):
    employee_id: uuid.UUID
    grade_no: int = Field(ge=1, le=20)
    step_no: int | None = Field(default=None, ge=1, le=40)
    effective_from: date | None = None


class ProposePromotion(_Strict):
    promotion_order_id: uuid.UUID


class ProposePunishment(_Strict):
    punishment_id: uuid.UUID
    grade_no: int = Field(ge=1, le=20)
    step_no: int = Field(ge=1, le=40)


class IncrementRun(_Strict):
    increment_date: date
    dry_run: bool = True


class ScaleChange(_Strict):
    to_scale_id: uuid.UUID
    effective_from: date


class BankAccountIn(_Strict):
    bank_name: str = Field(min_length=1, max_length=200)
    branch_name: str | None = Field(default=None, max_length=200)
    account_no: str = Field(min_length=4, max_length=34, pattern=r"^[0-9A-Za-z-]{4,34}$")
    routing_no: str | None = Field(default=None, max_length=20)
    effective_from: date


class FormulaCheck(_Strict):
    formula: str = Field(min_length=1, max_length=2000)


class FormulaTry(_Strict):
    formula: str = Field(min_length=1, max_length=2000)
    values: dict[str, int | float] = Field(default_factory=dict)


class GroupComponentIn(_Strict):
    component_id: uuid.UUID
    override_fixed_poisha: int | None = Field(default=None, ge=0)
    override_rate_bps: int | None = Field(default=None, ge=0)


class GroupComponentList(_Strict):
    items: list[GroupComponentIn] = Field(max_length=200)


class RunInputIn(_Strict):
    employee_id: uuid.UUID
    component_id: uuid.UUID
    amount_poisha: int = Field(ge=0)


class RunInputList(_Strict):
    items: list[RunInputIn] = Field(min_length=1, max_length=10_000)


def dump(model: BaseModel) -> dict[str, Any]:
    return model.model_dump()
