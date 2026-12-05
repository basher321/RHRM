"""Background lists of an employee (spec 33 D): one generic service over six tables.

Each kind declares its table, URL name, order and pydantic models. Rows are inserted
and updated under the caller's row-level security; the database rules (GPA within its
scale, board for SSC / HSC, passing year, experience before joining, ...) come back as
422 with the database's message.
"""

from dataclasses import dataclass
from typing import Any, LiteralString

from psycopg import AsyncConnection, sql
from psycopg.rows import dict_row
from pydantic import BaseModel

from app.db import fetch_all
from app.errors import AppError
from app.schemas.employee_background import (
    BankingDiplomaIn,
    BankingDiplomaPatch,
    ComputerCourseIn,
    ComputerCoursePatch,
    EducationIn,
    EducationPatch,
    PriorExperienceIn,
    PriorExperiencePatch,
    ProfessionalDegreeIn,
    ProfessionalDegreePatch,
    SiblingIn,
    SiblingPatch,
)
from app.schemas.pds import ChildIn, ChildPatch, SpouseIn, SpousePatch
from app.services.employees import ensure_visible
from app.updating import apply_update, current_version, parse_version, with_version


@dataclass(frozen=True, slots=True)
class Kind:
    url: str  # /employees/{id}/<url>, /employee-<url>/{row_id}
    table: str
    order: LiteralString  # constant ORDER BY list (column names only)
    create_model: type[BaseModel]
    patch_model: type[BaseModel]
    # Spouses / children (spec 47): the body's 'nid' is stored encrypted by
    # hr.set_pds_secret(<secret>, row id, value) and never returned (only nid_last4).
    secret: str | None = None

    @property
    def editable(self) -> frozenset[str]:
        return frozenset(self.patch_model.model_fields) - {"version", "nid"}


KINDS: tuple[Kind, ...] = (
    Kind("education", "employee_education", "passing_year, exam_name", EducationIn, EducationPatch),
    Kind(
        "banking-diplomas",
        "employee_banking_diplomas",
        "passed_month, exam, part",
        BankingDiplomaIn,
        BankingDiplomaPatch,
    ),
    Kind(
        "professional-degrees",
        "employee_professional_degrees",
        "passing_year, degree",
        ProfessionalDegreeIn,
        ProfessionalDegreePatch,
    ),
    Kind(
        "computer-courses",
        "employee_computer_courses",
        "passing_date, course_title",
        ComputerCourseIn,
        ComputerCoursePatch,
    ),
    Kind(
        "prior-experience",
        "employee_prior_experience",
        "from_date, organisation",
        PriorExperienceIn,
        PriorExperiencePatch,
    ),
    Kind("siblings", "employee_siblings", "date_of_birth NULLS LAST, name_en", SiblingIn, SiblingPatch),
    Kind("spouses", "employee_spouses", "created_at", SpouseIn, SpousePatch, "spouse_nid"),
    Kind(
        "children", "employee_children", "date_of_birth NULLS LAST, name_en", ChildIn, ChildPatch, "child_nid"
    ),
)
BY_URL = {k.url: k for k in KINDS}

_HIGHEST: LiteralString = "SELECT * FROM hr.v_employee_highest_education WHERE employee_id = %s"


async def list_rows(conn: AsyncConnection[Any], kind: Kind, employee_id: Any) -> list[dict[str, Any]]:
    await ensure_visible(conn, employee_id)
    query = sql.SQL("SELECT * FROM {} WHERE employee_id = %s ORDER BY {}, id").format(
        sql.Identifier("hr", kind.table), sql.SQL(kind.order)
    )
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, (employee_id,))
        return [_clean(with_version(r)) for r in await cur.fetchall()]


def _clean(row: dict[str, Any]) -> dict[str, Any]:
    """Encrypted columns never leave the server."""
    return {k: v for k, v in row.items() if not k.endswith("_enc")}


async def _set_secret(conn: AsyncConnection[Any], kind: Kind, row_id: Any, value: Any) -> dict[str, Any]:
    await conn.execute(
        "SELECT hr.set_pds_secret(%s, %s, %s)", (kind.secret, row_id, value.get_secret_value())
    )
    query = sql.SQL("SELECT * FROM {} WHERE id = %s").format(sql.Identifier("hr", kind.table))
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, (row_id,))
        row = await cur.fetchone()
    assert row is not None  # noqa: S101 - just updated
    return _clean(with_version(row))


async def add_row(
    conn: AsyncConnection[Any], kind: Kind, employee_id: Any, body: BaseModel
) -> dict[str, Any]:
    await ensure_visible(conn, employee_id)
    values = {"employee_id": employee_id, **body.model_dump()}
    secret = values.pop("nid", None)
    names = list(values)
    query = sql.SQL("INSERT INTO {table} ({cols}) VALUES ({vals}) RETURNING *").format(
        table=sql.Identifier("hr", kind.table),
        cols=sql.SQL(", ").join(sql.Identifier(n) for n in names),
        vals=sql.SQL(", ").join(sql.Placeholder() for _ in names),
    )
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, [values[n] for n in names])
        row = await cur.fetchone()
    assert row is not None  # noqa: S101 - INSERT ... RETURNING
    if secret is not None and kind.secret:
        return await _set_secret(conn, kind, row["id"], secret)
    return _clean(with_version(row))


async def update_row(
    conn: AsyncConnection[Any],
    kind: Kind,
    row_id: Any,
    version: str,
    changes: dict[str, Any],
    secret: Any = None,
) -> dict[str, Any]:
    """`secret`: the new NID (SecretStr) of a spouse / child; not part of `changes`."""
    changes = {k: v for k, v in changes.items() if k != "nid"}
    secret = secret if kind.secret else None
    if changes or secret is None:
        row = await apply_update(conn, ("hr", kind.table), row_id, version, changes, kind.editable)
    else:  # only the NID: check the version here
        current = await current_version(conn, ("hr", kind.table), row_id)
        if current is None:
            raise AppError(404, "not_found", "The record was not found.")
        if parse_version(current) != parse_version(version):
            raise AppError(
                409, "stale_version", "The record was changed by someone else. Reload it and try again."
            )
        row = {"id": row_id}
    if secret is not None:
        return await _set_secret(conn, kind, row["id"], secret)
    return _clean(row)


async def highest_education(conn: AsyncConnection[Any], employee_id: Any) -> dict[str, Any] | None:
    await ensure_visible(conn, employee_id)
    rows = await fetch_all(conn, _HIGHEST, (employee_id,))
    return rows[0] if rows else None
