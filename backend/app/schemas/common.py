"""Models shared by the administration APIs (spec 32)."""

import uuid
from typing import Any

from pydantic import BaseModel, ConfigDict, Field

CODE_PATTERN = r"^[a-z][a-z0-9_]*$"


class Versioned(BaseModel):
    """Base of every PATCH / status-change body: the version the client last read."""

    model_config = ConfigDict(extra="forbid")

    version: str = Field(min_length=1, max_length=64)


def changes_of(body: BaseModel) -> dict[str, Any]:
    """The fields the client actually sent (except version), as JSON-ready values."""
    return body.model_dump(mode="json", exclude_unset=True, exclude={"version"})


class UpdateArgs(BaseModel):
    """Arguments of every '<thing>.update' handler: apply `changes` if still at `version`."""

    id: uuid.UUID
    version: str
    changes: dict[str, Any]


class StatusArgs(BaseModel):
    """Arguments of a deactivate handler."""

    id: uuid.UUID
    version: str


class ImportArgs(BaseModel):
    """Arguments of an import handler: the checked CSV rows ({no, data})."""

    rows: list[dict[str, Any]]


class Pending(BaseModel):
    """202 answer when a change waits for approval."""

    approval_request_id: uuid.UUID
    status: str
