"""The shared update pattern (spec 32 B).

Every record the API returns carries "version": its updated_at as ISO text. A PATCH or a
status change sends that version back; the UPDATE runs WHERE id = ... AND updated_at =
version, so a change made by someone else in between gives 409 'stale_version' with the
current version instead of being overwritten. Only fields in the endpoint's allow-list
may change. Table and column names come from the code (psycopg.sql.Identifier); values
are always bound parameters.
"""

import uuid
from collections.abc import Collection, Mapping
from datetime import datetime
from typing import Any

from psycopg import AsyncConnection, sql
from psycopg.rows import dict_row

from app.errors import AppError


def version_of(row: Mapping[str, Any]) -> str | None:
    updated_at = row.get("updated_at")
    return updated_at.isoformat() if isinstance(updated_at, datetime) else None


def with_version(row: Mapping[str, Any]) -> dict[str, Any]:
    """The row as a dict plus "version" (when the row has updated_at)."""
    out = dict(row)
    version = version_of(out)
    if version is not None:
        out["version"] = version
    return out


def parse_version(version: str) -> datetime:
    try:
        parsed = datetime.fromisoformat(version)
    except (TypeError, ValueError):
        raise AppError(422, "invalid_input", "'version' is not a valid version value.") from None
    if parsed.tzinfo is None:
        raise AppError(422, "invalid_input", "'version' must include its time zone offset.")
    return parsed


def check_fields(changes: Mapping[str, Any], allowed: Collection[str]) -> None:
    """422 naming the first field that may not be changed here."""
    if not changes:
        raise AppError(422, "invalid_input", "Nothing to change.")
    for name in changes:
        if name not in allowed:
            raise AppError(
                422,
                "invalid_input",
                f"Field '{name}' cannot be changed here.",
                {"field": name, "allowed": sorted(allowed)},
            )


async def current_version(conn: AsyncConnection[Any], table: tuple[str, str], record_id: Any) -> str | None:
    query = sql.SQL("SELECT updated_at FROM {} WHERE id = %s").format(sql.Identifier(*table))
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, (record_id,))
        row = await cur.fetchone()
    return version_of(row) if row else None


async def apply_update(
    conn: AsyncConnection[Any],
    table: tuple[str, str],
    record_id: uuid.UUID,
    version: str,
    changes: Mapping[str, Any],
    allowed: Collection[str],
) -> dict[str, Any]:
    """UPDATE one row if it still has `version`; returns the new row with its version.
    404 when the row does not exist (or is not visible), 409 'stale_version' otherwise."""
    check_fields(changes, allowed)
    expected = parse_version(version)
    names = list(changes)
    query = sql.SQL("UPDATE {table} SET {sets} WHERE id = %s AND updated_at = %s RETURNING *").format(
        table=sql.Identifier(*table),
        sets=sql.SQL(", ").join(sql.SQL("{} = %s").format(sql.Identifier(n)) for n in names),
    )
    params = [changes[n] for n in names] + [record_id, expected]
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, params)
        row = await cur.fetchone()
    if row is not None:
        return with_version(row)

    current = await current_version(conn, table, record_id)
    if current is None:
        raise AppError(404, "not_found", "The record was not found.")
    raise AppError(
        409,
        "stale_version",
        "The record was changed by someone else. Reload it and try again.",
        {"current_version": current},
    )
