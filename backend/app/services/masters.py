"""The nine simple master lists (one generic service) and pay scales (spec 32 G).

Each master declares its table, code column and editable fields with their types. The
code is set once at create and never changes; deactivate sets is_active = false (rows
are never deleted). Table and column names come only from MASTERS below.
"""

from dataclasses import dataclass
from typing import Any, Literal, LiteralString

from psycopg import AsyncConnection, sql
from psycopg.rows import dict_row

from app.approvals import handler
from app.db import fetch_all, fetch_one, fetch_val
from app.errors import AppError
from app.listing import F, ListSpec, table
from app.schemas.masters import (
    GenerateStepsArgs,
    MasterCreateArgs,
    MasterStatusArgs,
    MasterUpdateArgs,
    PayScaleCreate,
)
from app.updating import apply_update, with_version

Kind = Literal["text", "int", "bool", "text_array"]


@dataclass(frozen=True, slots=True)
class Master:
    table: str
    code: str
    fields: dict[str, Kind]  # editable columns


_NAMES: dict[str, Kind] = {"name_en": "text", "name_bn": "text", "sort_order": "int"}

MASTERS: dict[str, Master] = {
    "designations": Master(
        "designations",
        "desig_code",
        {
            **_NAMES,
            "short_name": "text",
            "staff_category": "text",
            "cadre": "text",
            "default_grade_no": "int",
            "rank_order": "int",
            "grade_confirmed": "bool",
        },
    ),
    "posts": Master(
        "posts",
        "post_code",
        {
            **_NAMES,
            "allowed_office_levels": "text_array",
            "is_head_of_office": "bool",
        },
    ),
    "employee_classes": Master("employee_classes", "class_code", {**_NAMES, "is_regular": "bool"}),
    "employment_statuses": Master(
        "employment_statuses",
        "status_code",
        {
            **_NAMES,
            "status_kind": "text",
            "draws_salary": "bool",
        },
    ),
    "quota_types": Master("quota_types", "quota_code", dict(_NAMES)),
    "religions": Master("religions", "religion_code", dict(_NAMES)),
    "leave_types": Master(
        "leave_types",
        "leave_code",
        {
            **_NAMES,
            "pay_rule": "text",
            "accrual_rule": "text",
            "accrual_divisor": "int",
            "annual_quota_days": "int",
            "max_balance_days": "int",
            "max_days_per_spell": "int",
            "max_times_in_service": "int",
            "gender_rule": "text",
            "is_encashable": "bool",
            "needs_certificate": "bool",
            "is_prl": "bool",
            "rules_confirmed": "bool",
        },
    ),
    "exam_levels": Master(
        "exam_levels",
        "level_code",
        {
            **_NAMES,
            "level_rank": "int",
            "needs_board": "bool",
        },
    ),
    "education_boards": Master("education_boards", "board_code", dict(_NAMES)),
}


def master(name: str) -> Master:
    found = MASTERS.get(name)
    if found is None:
        raise AppError(404, "not_found", f"Unknown master list '{name}'.", {"allowed": sorted(MASTERS)})
    return found


_SPECS: dict[str, ListSpec] = {
    name: ListSpec(
        source=table("hr", m.table),
        fields={
            "code": F(m.code, "text", sortable=True),
            "name": F("name_en", "text", sortable=True),
            "active": F("is_active", "bool"),
            "sort_order": F("sort_order", "int", sortable=True),
        },
        text_columns=(m.code, "name_en", "name_bn"),
        default_sort="sort_order,code",
    )
    for name, m in MASTERS.items()
}


def list_spec(name: str) -> ListSpec:
    master(name)
    return _SPECS[name]


def _value(name: str, kind: Kind, value: Any) -> Any:
    if value is None:
        return None
    ok = (
        (kind == "text" and isinstance(value, str))
        or (kind == "int" and isinstance(value, int) and not isinstance(value, bool))
        or (kind == "bool" and isinstance(value, bool))
        or (kind == "text_array" and isinstance(value, list) and all(isinstance(v, str) for v in value))
    )
    if not ok:
        raise AppError(422, "invalid_input", f"Field '{name}' must be {kind}.", {"field": name, "type": kind})
    return value


def check_values(m: Master, values: dict[str, Any], creating: bool) -> dict[str, Any]:
    """Allowed fields with values of the right type. The code only at create."""
    if not values:
        raise AppError(422, "invalid_input", "Nothing to save.")
    out: dict[str, Any] = {}
    for name, value in values.items():
        if name == m.code:
            if not creating:
                raise AppError(422, "code_immutable", f"'{m.code}' cannot change.", {"field": name})
            out[name] = _value(name, "text", value)
        elif name in m.fields:
            out[name] = _value(name, m.fields[name], value)
        else:
            raise AppError(
                422,
                "invalid_input",
                f"Field '{name}' cannot be set here.",
                {"field": name, "allowed": sorted([m.code, *m.fields]) if creating else sorted(m.fields)},
            )
    if creating and not out.get(m.code):
        raise AppError(422, "invalid_input", f"'{m.code}' is required.", {"field": m.code})
    return out


async def get_item(conn: AsyncConnection[Any], name: str, item_id: Any) -> dict[str, Any]:
    m = master(name)
    query = sql.SQL("SELECT * FROM {} WHERE id = %s").format(sql.Identifier("hr", m.table))
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, (item_id,))
        row = await cur.fetchone()
    if row is None:
        raise AppError(404, "not_found", "The record was not found.")
    return with_version(row)


@handler("masters.create", MasterCreateArgs)
async def create_item(conn: AsyncConnection[Any], args: MasterCreateArgs) -> dict[str, Any]:
    m = master(args.master)
    values = check_values(m, args.values, creating=True)
    names = list(values)
    query = sql.SQL("INSERT INTO {table} ({cols}) VALUES ({vals}) RETURNING *").format(
        table=sql.Identifier("hr", m.table),
        cols=sql.SQL(", ").join(sql.Identifier(n) for n in names),
        vals=sql.SQL(", ").join(sql.Placeholder() for _ in names),
    )
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, [values[n] for n in names])
        row = await cur.fetchone()
    assert row is not None  # noqa: S101
    return with_version(row)


@handler("masters.update", MasterUpdateArgs)
async def update_item(conn: AsyncConnection[Any], args: MasterUpdateArgs) -> dict[str, Any]:
    m = master(args.master)
    changes = check_values(m, args.changes, creating=False)
    return await apply_update(conn, ("hr", m.table), args.id, args.version, changes, m.fields.keys())


@handler("masters.deactivate", MasterStatusArgs)
async def deactivate_item(conn: AsyncConnection[Any], args: MasterStatusArgs) -> dict[str, Any]:
    m = master(args.master)
    return await apply_update(
        conn, ("hr", m.table), args.id, args.version, {"is_active": False}, {"is_active"}
    )


# Pay scales ---------------------------------------------------------------------------

PAY_SCALES = ListSpec(
    source=table("hr", "pay_scales"),
    fields={
        "code": F("scale_code", "text", sortable=True),
        "name": F("name_en", "text", sortable=True),
        "current": F("is_current", "bool"),
        "active": F("is_active", "bool"),
        "effective_from": F("effective_from", "date", sortable=True),
    },
    text_columns=("scale_code", "name_en"),
    default_sort="-effective_from",
)

_SCALE: LiteralString = "SELECT * FROM hr.pay_scales WHERE id = %s"
_GRADES: LiteralString = "SELECT * FROM hr.pay_grades WHERE pay_scale_id = %s ORDER BY grade_no"
_STEPS: LiteralString = (
    "SELECT v.grade_no, v.step_no, v.basic_poisha, v.basic_taka"
    " FROM hr.v_pay_grade_steps v JOIN hr.pay_scales s ON s.scale_code = v.scale_code"
    " WHERE s.id = %s ORDER BY v.grade_no, v.step_no"
)
_INSERT_SCALE: LiteralString = (
    "INSERT INTO hr.pay_scales (scale_code, name_en, effective_from, effective_to,"
    " annual_increment_bps, step_rounding_poisha, is_current)"
    " VALUES (%s, %s, %s, %s, %s, %s, %s) RETURNING *"
)
_INSERT_GRADE: LiteralString = (
    "INSERT INTO hr.pay_grades (pay_scale_id, grade_no, start_basic_poisha, max_basic_poisha)"
    " VALUES (%s, %s, %s, %s) RETURNING *"
)
_GENERATE: LiteralString = "SELECT hr.generate_grade_steps(%s)"


async def scale_grades(conn: AsyncConnection[Any], scale_id: Any) -> dict[str, Any]:
    scale = await fetch_one(conn, _SCALE, (scale_id,))
    if scale is None:
        raise AppError(404, "not_found", "The pay scale was not found.")
    steps: dict[int, list[dict[str, Any]]] = {}
    for step in await fetch_all(conn, _STEPS, (scale_id,)):
        steps.setdefault(step["grade_no"], []).append(
            {k: step[k] for k in ("step_no", "basic_poisha", "basic_taka")}
        )
    grades = [
        {**with_version(g), "steps": steps.get(g["grade_no"], [])}
        for g in await fetch_all(conn, _GRADES, (scale_id,))
    ]
    return {"pay_scale": with_version(scale), "grades": grades}


@handler("pay_scales.create", PayScaleCreate)
async def create_pay_scale(conn: AsyncConnection[Any], args: PayScaleCreate) -> dict[str, Any]:
    scale = await fetch_one(
        conn,
        _INSERT_SCALE,
        (
            args.scale_code,
            args.name_en,
            args.effective_from,
            args.effective_to,
            args.annual_increment_bps,
            args.step_rounding_poisha,
            args.is_current,
        ),
    )
    assert scale is not None  # noqa: S101
    for grade in args.grades:
        await conn.execute(
            _INSERT_GRADE, (scale["id"], grade.grade_no, grade.start_basic_poisha, grade.max_basic_poisha)
        )
    return await scale_grades(conn, scale["id"])


@handler("pay_grades.generate_steps", GenerateStepsArgs)
async def generate_steps(conn: AsyncConnection[Any], args: GenerateStepsArgs) -> dict[str, Any]:
    created = await fetch_val(conn, _GENERATE, (args.pay_grade_id,))
    return {"pay_grade_id": args.pay_grade_id, "steps_created": created}
