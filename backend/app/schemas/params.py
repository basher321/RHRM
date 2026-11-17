"""Request models of the settings API (spec 32 E)."""

import uuid
from datetime import date

from pydantic import BaseModel, ConfigDict, Field


class ParamValueIn(BaseModel):
    """A new value from effective_from; office_id NULL = the global value."""

    model_config = ConfigDict(extra="forbid")

    value: str = Field(max_length=4000)
    effective_from: date
    office_id: uuid.UUID | None = None


class ParamValueArgs(ParamValueIn):
    param_key: str
