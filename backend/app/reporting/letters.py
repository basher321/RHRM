"""Letters and certificates (spec 41 G). Each template reads one row for a record id from its
view (hr.letter_templates.source_object, security_invoker), so a letter can be produced only
for a record the user can see; the user also needs 'view' on the template's resource."""

import re
from typing import Any

from psycopg import AsyncConnection, sql
from psycopg.rows import dict_row

from app.db import fetch_one, fetch_val
from app.errors import AppError

_VIEW = re.compile(r"^hr\.(v_[a-z0-9_]+)$")


async def template(conn: AsyncConnection[Any], code: str) -> dict[str, Any]:
    row = await fetch_one(
        conn, "SELECT * FROM hr.letter_templates WHERE template_code = %s AND is_active", (code,)
    )
    if row is None:
        raise AppError(404, "not_found", f"Unknown letter '{code}'.")
    if not await fetch_val(conn, "SELECT hr.has_permission(%s, 'view')", (row["resource_code"],)):
        raise AppError(
            403,
            "forbidden",
            f"You do not have 'view' permission on '{row['resource_code']}'.",
            {"resource": row["resource_code"], "action": "view"},
        )
    return row


async def record(
    conn: AsyncConnection[Any], tpl: dict[str, Any], record_id: Any, fiscal_year: int | None = None
) -> dict[str, Any]:
    """The letter's data row; 404 when the record does not exist or is not visible."""
    m = _VIEW.match(str(tpl["source_object"]))
    if m is None:
        raise AppError(500, "bad_template", "The letter template has an invalid source.")
    query = sql.SQL("SELECT * FROM {v} WHERE record_id = %s").format(v=sql.Identifier("hr", m.group(1)))
    params: list[Any] = [record_id]
    if tpl["template_code"] == "tax_certificate":
        if fiscal_year is None:
            raise AppError(
                422,
                "invalid_input",
                "fiscal_year is required for a tax certificate.",
                {"field": "fiscal_year"},
            )
        query = query + sql.SQL(" AND fiscal_year = %s")
        params.append(fiscal_year)
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, params)
        row = await cur.fetchone()
    if row is None:
        raise AppError(404, "not_found", "The record was not found.")
    return dict(row)
