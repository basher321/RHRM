"""Small shared helpers for the module APIs (specs 34-43): insert a row from an allow-list,
read one row of a constant source, and call a database function.

Table and column names come only from the calling code (psycopg.sql.Identifier); every
value is a bound parameter.
"""

from collections.abc import Collection, Mapping
from typing import Any, LiteralString

from psycopg import AsyncConnection, sql
from psycopg.rows import dict_row

from app.errors import AppError
from app.updating import with_version


async def insert(
    conn: AsyncConnection[Any], table: tuple[str, str], values: Mapping[str, Any], allowed: Collection[str]
) -> dict[str, Any]:
    """INSERT the allowed, non-None values; returns the new row with its version."""
    names = [n for n in values if n in allowed and values[n] is not None]
    query = sql.SQL("INSERT INTO {t} ({c}) VALUES ({v}) RETURNING *").format(
        t=sql.Identifier(*table),
        c=sql.SQL(", ").join(sql.Identifier(n) for n in names),
        v=sql.SQL(", ").join(sql.Placeholder() for _ in names),
    )
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, [values[n] for n in names])
        row = await cur.fetchone()
    assert row is not None  # noqa: S101 - INSERT ... RETURNING
    return with_version(row)


async def one(
    conn: AsyncConnection[Any], source: LiteralString, key: str, value: Any, label: str
) -> dict[str, Any]:
    """The row of a constant SELECT (as a subquery) whose `key` column equals value; 404
    when not found or not visible."""
    query = sql.SQL("SELECT * FROM ({src}) r WHERE {k} = %s").format(
        src=sql.SQL(source), k=sql.Identifier(key)
    )
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, (value,))
        row = await cur.fetchone()
    if row is None:
        raise AppError(404, "not_found", f"The {label} was not found.")
    return with_version(row)


async def rows(conn: AsyncConnection[Any], query: LiteralString, params: Any = None) -> list[dict[str, Any]]:
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, params)
        return [with_version(r) for r in await cur.fetchall()]


def days_text(x100: int | None) -> str | None:
    """Days held as x100 integers -> '12.50'."""
    if x100 is None:
        return None
    sign = "-" if x100 < 0 else ""
    v = abs(int(x100))
    return f"{sign}{v // 100}.{v % 100:02d}"
