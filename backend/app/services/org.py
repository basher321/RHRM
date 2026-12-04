"""Offices, departments, geography and their CSV imports (spec 32 G)."""

from datetime import date
from typing import Any, LiteralString

from psycopg import AsyncConnection, sql

from app.approvals import handler
from app.db import fetch_all, fetch_one, fetch_val
from app.errors import AppError
from app.importing import CsvRow, dependency_order, rows_from_args, run_rows
from app.listing import F, ListSpec, table
from app.schemas.common import ImportArgs, UpdateArgs
from app.schemas.org import CloseArgs, DepartmentCreate, OfficeCreate
from app.services.common import nest, one_or_404
from app.updating import apply_update, with_version

# Offices ------------------------------------------------------------------------------

# hr.v_offices without path and active_child_count: those two are per-row subqueries and
# would run for every row behind the page; GET /admin/offices/{id} returns them.
OFFICES = ListSpec(
    source=table("hr", "v_offices"),
    columns=(
        "id",
        "office_code",
        "name_en",
        "name_bn",
        "office_level",
        "parent_id",
        "parent_name_en",
        "geo_district_id",
        "district_name_en",
        "division_name_en",
        "address_line",
        "phone",
        "email",
        "opened_on",
        "closed_on",
        "is_active",
        "is_sample",
        "created_at",
        "updated_at",
    ),
    fields={
        "code": F("office_code", "text", sortable=True),
        "name": F("name_en", "text", sortable=True),
        "level": F("office_level", "text", sortable=True),
        "parent": F("parent_id", "uuid"),
        "district": F("geo_district_id", "uuid"),
        "active": F("is_active", "bool"),
        "opened_on": F("opened_on", "date", sortable=True),
    },
    text_columns=("office_code", "name_en", "name_bn"),
    default_sort="code",
)

OFFICE_EDITABLE = frozenset(
    {"name_en", "name_bn", "parent_id", "geo_district_id", "address_line", "phone", "email", "opened_on"}
)
OFFICE_CSV_COLUMNS = (
    "office_code",
    "name_en",
    "name_bn",
    "office_level",
    "parent_code",
    "district_code",
    "address_line",
    "phone",
    "email",
    "opened_on",
)

_TREE: LiteralString = (
    "SELECT id, office_code, name_en, name_bn, office_level, parent_id, is_active, updated_at"
    " FROM hr.offices WHERE is_active OR %s ORDER BY office_code"
)
_GET_OFFICE: LiteralString = "SELECT * FROM hr.v_offices WHERE id = %s"
_INSERT_OFFICE: LiteralString = (
    "INSERT INTO hr.offices (office_code, name_en, name_bn, office_level, parent_id, geo_district_id,"
    " address_line, phone, email, opened_on)"
    " VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s) RETURNING *"
)
_OFFICE_BY_CODE: LiteralString = "SELECT id FROM hr.offices WHERE office_code = %s"
_DISTRICT_BY_CODE: LiteralString = "SELECT id FROM hr.geo_districts WHERE code = %s"


async def office_tree(conn: AsyncConnection[Any], include_closed: bool) -> list[dict[str, Any]]:
    return nest(await fetch_all(conn, _TREE, (include_closed,)))


async def get_office(conn: AsyncConnection[Any], office_id: Any) -> dict[str, Any]:
    return await one_or_404(conn, _GET_OFFICE, (office_id,), "office")


async def _insert_office(conn: AsyncConnection[Any], values: tuple[Any, ...]) -> dict[str, Any]:
    row = await fetch_one(conn, _INSERT_OFFICE, values)
    assert row is not None  # noqa: S101 - INSERT ... RETURNING always returns the row
    return with_version(row)


@handler("offices.create", OfficeCreate)
async def create_office(conn: AsyncConnection[Any], args: OfficeCreate) -> dict[str, Any]:
    return await _insert_office(
        conn,
        (
            args.office_code,
            args.name_en,
            args.name_bn,
            args.office_level,
            args.parent_id,
            args.geo_district_id,
            args.address_line,
            args.phone,
            args.email,
            args.opened_on,
        ),
    )


@handler("offices.update", UpdateArgs)
async def update_office(conn: AsyncConnection[Any], args: UpdateArgs) -> dict[str, Any]:
    return await apply_update(conn, ("hr", "offices"), args.id, args.version, args.changes, OFFICE_EDITABLE)


@handler("offices.close", CloseArgs)
async def close_office(conn: AsyncConnection[Any], args: CloseArgs) -> dict[str, Any]:
    """The database refuses while the office has active child offices (422 with its message)."""
    return await apply_update(
        conn,
        ("hr", "offices"),
        args.id,
        args.version,
        {"is_active": False, "closed_on": args.closed_on},
        {"is_active", "closed_on"},
    )


def _date_cell(row: CsvRow, column: str) -> date | None:
    raw = row.data.get(column)
    if raw is None:
        return None
    try:
        return date.fromisoformat(raw)
    except ValueError:
        raise AppError(422, "bad_value", f"{column} '{raw}' is not a date (YYYY-MM-DD)") from None


async def _apply_office_row(conn: AsyncConnection[Any], row: CsvRow) -> None:
    d = row.data
    parent_id = None
    if d.get("parent_code"):
        parent_id = await fetch_val(conn, _OFFICE_BY_CODE, (d["parent_code"],))
        if parent_id is None:
            raise AppError(422, "bad_parent", f"Parent office '{d['parent_code']}' not found")
    district_id = None
    if d.get("district_code"):
        district_id = await fetch_val(conn, _DISTRICT_BY_CODE, (d["district_code"],))
        if district_id is None:
            raise AppError(422, "bad_district", f"District '{d['district_code']}' not found")
    await _insert_office(
        conn,
        (
            d.get("office_code"),
            d.get("name_en"),
            d.get("name_bn"),
            d.get("office_level"),
            parent_id,
            district_id,
            d.get("address_line"),
            d.get("phone"),
            d.get("email"),
            _date_cell(row, "opened_on"),
        ),
    )


async def import_offices(conn: AsyncConnection[Any], rows: list[CsvRow], commit: bool) -> dict[str, Any]:
    """Parents first (they may appear later in the file); see app.importing."""
    ordered, refused = dependency_order(rows, "office_code", "parent_code")
    return await run_rows(conn, ordered, _apply_office_row, commit, "office_code", refused, rows)


@handler("offices.import", ImportArgs)
async def import_offices_approved(conn: AsyncConnection[Any], args: ImportArgs) -> dict[str, Any]:
    return await import_offices(conn, rows_from_args(args.rows), commit=True)


# Departments --------------------------------------------------------------------------

DEPARTMENTS = ListSpec(
    source=table("hr", "departments"),
    fields={
        "code": F("dept_code", "text", sortable=True),
        "name": F("name_en", "text", sortable=True),
        "office": F("office_id", "uuid"),
        "parent": F("parent_department_id", "uuid"),
        "active": F("is_active", "bool"),
    },
    text_columns=("dept_code", "name_en", "name_bn"),
    default_sort="code",
)
DEPARTMENT_EDITABLE = frozenset({"name_en", "name_bn", "parent_department_id", "is_active"})

_INSERT_DEPARTMENT: LiteralString = (
    "INSERT INTO hr.departments (dept_code, name_en, name_bn, office_id, parent_department_id)"
    " VALUES (%s, %s, %s, %s, %s) RETURNING *"
)


@handler("departments.create", DepartmentCreate)
async def create_department(conn: AsyncConnection[Any], args: DepartmentCreate) -> dict[str, Any]:
    row = await fetch_one(
        conn,
        _INSERT_DEPARTMENT,
        (args.dept_code, args.name_en, args.name_bn, args.office_id, args.parent_department_id),
    )
    assert row is not None  # noqa: S101
    return with_version(row)


@handler("departments.update", UpdateArgs)
async def update_department(conn: AsyncConnection[Any], args: UpdateArgs) -> dict[str, Any]:
    return await apply_update(
        conn, ("hr", "departments"), args.id, args.version, args.changes, DEPARTMENT_EDITABLE
    )


# Geography ----------------------------------------------------------------------------

DIVISIONS = ListSpec(
    source=table("hr", "geo_divisions"),
    fields={"code": F("code", "text", sortable=True), "name": F("name_en", "text", sortable=True)},
    text_columns=("code", "name_en", "name_bn"),
    default_sort="code",
)
DISTRICTS = ListSpec(
    source=table("hr", "geo_districts"),
    fields={
        "code": F("code", "text", sortable=True),
        "name": F("name_en", "text", sortable=True),
        "division": F("geo_division_id", "uuid"),
    },
    text_columns=("code", "name_en", "name_bn"),
    default_sort="name",
)
THANAS = ListSpec(
    source=table("hr", "geo_thanas"),
    fields={
        "code": F("code", "text", sortable=True),
        "name": F("name_en", "text", sortable=True),
        "district": F("geo_district_id", "uuid"),
    },
    text_columns=("code", "name_en", "name_bn"),
    default_sort="name",
)


def parent_filter(column: str, value: Any) -> tuple[sql.Composable, list[Any]]:
    """base_where for ?division= / ?district= (a fixed column from the code)."""
    return sql.SQL("{} = %s").format(sql.Identifier(column)), [value]


THANA_CSV_COLUMNS = ("district_code", "name_en", "name_bn", "code")
_ADD_THANA: LiteralString = "SELECT hr.add_thana(%s, %s, %s, %s)"


async def _apply_thana_row(conn: AsyncConnection[Any], row: CsvRow) -> None:
    d = row.data
    await conn.execute(
        _ADD_THANA, (d.get("district_code"), d.get("name_en"), d.get("name_bn"), d.get("code"))
    )


async def import_thanas(conn: AsyncConnection[Any], rows: list[CsvRow], commit: bool) -> dict[str, Any]:
    return await run_rows(conn, rows, _apply_thana_row, commit, "name_en")


@handler("thanas.import", ImportArgs)
async def import_thanas_approved(conn: AsyncConnection[Any], args: ImportArgs) -> dict[str, Any]:
    return await import_thanas(conn, rows_from_args(args.rows), commit=True)
