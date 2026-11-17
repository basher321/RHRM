"""Request models of the menu builder, personal shortcuts and field help (spec 32 D)."""

import uuid

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.common import CODE_PATTERN, Versioned


class MenuCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    menu_code: str = Field(pattern=CODE_PATTERN, max_length=60)
    parent_id: uuid.UUID | None = None
    label_en: str = Field(min_length=1, max_length=200)
    label_bn: str | None = Field(default=None, max_length=200)
    route: str | None = Field(default=None, max_length=300)
    resource_id: uuid.UUID | None = None
    sort_order: int = Field(default=100, ge=-32768, le=32767)


class MenuPatch(Versioned):
    parent_id: uuid.UUID | None = None
    label_en: str | None = Field(default=None, min_length=1, max_length=200)
    label_bn: str | None = Field(default=None, max_length=200)
    route: str | None = Field(default=None, max_length=300)
    resource_id: uuid.UUID | None = None
    sort_order: int | None = Field(default=None, ge=-32768, le=32767)
    is_active: bool | None = None


class ShortcutIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    menu_code: str = Field(min_length=1, max_length=60)
    label_override: str | None = Field(default=None, max_length=100)
    sort_order: int = Field(default=100, ge=-32768, le=32767)


class ShortcutList(BaseModel):
    model_config = ConfigDict(extra="forbid")

    items: list[ShortcutIn] = Field(max_length=50)


class FieldHelpIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    screen_code: str = Field(min_length=1, max_length=100)
    field_name: str = Field(min_length=1, max_length=100)
    help_en: str = Field(min_length=1, max_length=4000)
    help_bn: str | None = Field(default=None, max_length=4000)


class FieldHelpList(BaseModel):
    model_config = ConfigDict(extra="forbid")

    items: list[FieldHelpIn] = Field(min_length=1, max_length=500)
