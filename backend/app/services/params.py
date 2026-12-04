"""System parameters: current values, history and new values (spec 32 E).

A new value is a new row from its effective_from (history is never overwritten), either
global (office_id NULL) or for one office; hr.param_for_office picks the nearest office.
The value is checked against the key's value_type; a key with is_editable = false
cannot be changed through the API (403).
"""

import re
from datetime import date
from typing import Any, LiteralString

from psycopg import AsyncConnection, sql

from app.approvals import handler
from app.db import fetch_one
from app.errors import AppError
from app.listing import F, ListSpec, subquery
from app.schemas.params import ParamValueArgs
from app.updating import with_version

# The value in force today for every key, globally and per office.
CURRENT = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT DISTINCT ON (sp.param_key, sp.office_id)"
            " sp.id, sp.param_key, sp.category, sp.value_type, sp.param_value, sp.effective_from,"
            " sp.office_id, o.office_code, o.name_en AS office_name_en, sp.description_en,"
            " sp.description_bn, sp.is_editable, sp.created_at, sp.updated_at"
            " FROM hr.system_parameters sp LEFT JOIN hr.offices o ON o.id = sp.office_id"
            " WHERE sp.effective_from <= current_date"
            " ORDER BY sp.param_key, sp.office_id, sp.effective_from DESC"
        )
    ),
    fields={
        "key": F("param_key", "text", sortable=True),
        "category": F("category", "text", sortable=True),
        "value_type": F("value_type", "text"),
        "office": F("office_id", "uuid"),
        "editable": F("is_editable", "bool"),
    },
    text_columns=("param_key", "description_en"),
    default_sort="category,key",
)

HISTORY = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT sp.id, sp.param_key, sp.category, sp.value_type, sp.param_value, sp.effective_from,"
            " sp.office_id, o.office_code, o.name_en AS office_name_en, sp.description_en,"
            " sp.description_bn, sp.is_editable, sp.created_at, sp.updated_at"
            " FROM hr.system_parameters sp LEFT JOIN hr.offices o ON o.id = sp.office_id"
        )
    ),
    fields={
        "office": F("office_id", "uuid"),
        "effective_from": F("effective_from", "date", sortable=True),
    },
    text_columns=("param_value",),
    default_sort="-effective_from",
)

_META: LiteralString = (
    "SELECT category, value_type, is_editable, description_en, description_bn"
    " FROM hr.system_parameters WHERE param_key = %s AND office_id IS NULL"
    " ORDER BY effective_from DESC LIMIT 1"
)
_INSERT: LiteralString = (
    "INSERT INTO hr.system_parameters (param_key, category, value_type, param_value, effective_from,"
    " description_en, description_bn, is_editable, office_id)"
    " VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s) RETURNING *"
)

_INTEGER = re.compile(r"^-?\d{1,18}$")
_WHOLE = re.compile(r"^\d{1,18}$")


def key_filter(param_key: str) -> tuple[sql.Composable, list[Any]]:
    return sql.SQL("param_key = %s"), [param_key]


async def meta(conn: AsyncConnection[Any], param_key: str) -> dict[str, Any]:
    """The key's definition (from its latest global row); 404 / 403 when it cannot be set."""
    row = await fetch_one(conn, _META, (param_key,))
    if row is None:
        raise AppError(404, "not_found", f"System parameter '{param_key}' was not found.")
    if not row["is_editable"]:
        raise AppError(403, "not_editable", f"System parameter '{param_key}' cannot be changed here.")
    return row


def check_value(value_type: str, value: str) -> str:
    """The value in its stored text form, or 422 'invalid_value'."""
    text = value.strip()
    normalised: str | None = None
    if value_type == "text":
        normalised = value if value != "" else None
    elif value_type == "integer" and _INTEGER.match(text):
        normalised = str(int(text))
    elif value_type in ("bps", "poisha") and _WHOLE.match(text):
        normalised = str(int(text))
    elif value_type == "boolean" and text.lower() in ("true", "false"):
        normalised = text.lower()
    elif value_type == "date":
        try:
            normalised = date.fromisoformat(text).isoformat()
        except ValueError:
            normalised = None
    if normalised is None:
        raise AppError(
            422, "invalid_value", f"'{value}' is not a valid {value_type} value.", {"value_type": value_type}
        )
    return normalised


@handler("parameters.add_value", ParamValueArgs)
async def add_value(conn: AsyncConnection[Any], args: ParamValueArgs) -> dict[str, Any]:
    definition = await meta(conn, args.param_key)
    value = check_value(definition["value_type"], args.value)
    row = await fetch_one(
        conn,
        _INSERT,
        (
            args.param_key,
            definition["category"],
            definition["value_type"],
            value,
            args.effective_from,
            definition["description_en"],
            definition["description_bn"],
            True,
            args.office_id,
        ),
    )
    assert row is not None  # noqa: S101
    return with_version(row)
