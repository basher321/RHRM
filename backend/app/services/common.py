"""Small helpers shared by the services."""

import uuid
from collections.abc import Sequence
from typing import Any, LiteralString

from psycopg import AsyncConnection

from app.db import Params, fetch_one
from app.errors import AppError
from app.updating import with_version


async def one_or_404(
    conn: AsyncConnection[Any], query: LiteralString, params: Params, what: str
) -> dict[str, Any]:
    row = await fetch_one(conn, query, params)
    if row is None:
        raise AppError(404, "not_found", f"The {what} was not found.")
    return with_version(row)


def nest(rows: Sequence[dict[str, Any]], parent_key: str = "parent_id") -> list[dict[str, Any]]:
    """Builds a tree from rows with id and parent_key; rows whose parent is not in the list
    become roots. Every node gets "children"."""
    nodes: dict[uuid.UUID, dict[str, Any]] = {r["id"]: {**with_version(r), "children": []} for r in rows}
    roots: list[dict[str, Any]] = []
    for row in rows:
        node = nodes[row["id"]]
        parent = nodes.get(row.get(parent_key))  # type: ignore[arg-type]
        (parent["children"] if parent is not None else roots).append(node)
    return roots
