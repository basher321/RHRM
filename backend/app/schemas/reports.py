"""Request bodies of the report output API (spec 41)."""

import uuid
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field

Format = Literal["screen", "pdf", "xlsx", "docx", "html", "csv"]
FileFormat = Literal["pdf", "xlsx", "docx", "html", "csv"]


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class RunIn(_Strict):
    params: dict[str, Any] = Field(default_factory=dict)
    format: Format = "screen"
    email_to: list[str] | None = Field(default=None, max_length=20)
    page: int = Field(default=1, ge=1, le=1_000_000)
    page_size: int = Field(default=50, ge=1, le=200)


class EmailIn(_Strict):
    to: list[str] = Field(min_length=1, max_length=20)
    subject: str | None = Field(default=None, max_length=200)
    message: str | None = Field(default=None, max_length=4000)


class LetterIn(_Strict):
    record_id: uuid.UUID
    format: Literal["pdf", "docx"] = "pdf"
    fiscal_year: int | None = Field(default=None, ge=2000, le=2200)


class AdhocIn(_Strict):
    dataset_code: str = Field(min_length=1, max_length=60)
    definition: dict[str, Any]


class AdhocRunIn(AdhocIn):
    format: FileFormat = "xlsx"
    email_to: list[str] | None = Field(default=None, max_length=20)


class SavedIn(_Strict):
    name: str = Field(min_length=1, max_length=200)
    dataset_code: str = Field(min_length=1, max_length=60)
    definition: dict[str, Any]
    is_shared: bool = False


class SavedPatch(_Strict):
    version: str
    name: str | None = Field(default=None, min_length=1, max_length=200)
    definition: dict[str, Any] | None = None
    is_shared: bool | None = None


class SavedRunIn(_Strict):
    format: FileFormat = "xlsx"
    email_to: list[str] | None = Field(default=None, max_length=20)
