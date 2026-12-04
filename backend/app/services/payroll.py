# ruff: noqa: S608 - every SQL text here is built only from constants in this file;
# request values are always bound parameters.
"""Pay fixation and payroll engine API (spec 39).

Lists, single records, create, edit and status actions use the register engine
(app/services/registers.py) with the definitions below; the other operations call the
database functions of steps 12, 21 and 22 directly. Pay is never calculated in Python:
every figure comes from the database. Bank account numbers are never read back here.
"""

import csv
import io
import uuid
from collections.abc import Mapping
from datetime import date
from decimal import Decimal, InvalidOperation
from typing import Any, LiteralString

import psycopg
from psycopg import AsyncConnection, sql
from psycopg.rows import dict_row
from psycopg.types.json import Jsonb

from app.crud import insert, rows
from app.db import fetch_all, fetch_one, fetch_val, long_statement
from app.errors import AppError
from app.listing import F, ListSpec, table
from app.services import registers as eng
from app.services.register_defs import EMP, EMP_FIELDS, EMP_TEXT, JOIN_EMP
from app.services.registers import Action, Register
from app.updating import apply_update, version_of, with_version

PAYROLL = "payroll_runs"
FIXATION = "pay_fixation"

# --- A. Pay fixation ----------------------------------------------------------------------

FIXATIONS = Register(
    resource=FIXATION,
    table="pay_fixations",
    source=(
        "SELECT t.*, " + EMP + ", g.grade_no, s.scale_code, s.name_en AS pay_scale_name_en,"
        " (SELECT p.basic_poisha FROM hr.pay_fixations p WHERE p.employee_id = t.employee_id"
        "   AND p.status = 'issued' AND p.effective_from < t.effective_from"
        "   ORDER BY p.effective_from DESC LIMIT 1) AS previous_basic_poisha,"
        " b.batch_code"
        " FROM hr.pay_fixations t JOIN hr.pay_grades g ON g.id = t.pay_grade_id"
        " JOIN hr.pay_scales s ON s.id = g.pay_scale_id"
        " LEFT JOIN hr.pay_fixation_batches b ON b.id = t.batch_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "kind": F("fixation_kind", "text"),
        "status": F("status", "text"),
        "effective_from": F("effective_from", "date", sortable=True),
        "grade": F("grade_no", "int"),
        "batch": F("batch_id", "uuid"),
    },
    text=(*EMP_TEXT, "order_no"),
    sort="-effective_from",
    create=(
        "employee_id",
        "pay_grade_id",
        "step_no",
        "basic_poisha",
        "personal_pay_poisha",
        "fixation_kind",
        "source_promotion_order_id",
        "source_punishment_id",
        "source_appointment_id",
        "order_no",
        "order_date",
        "effective_from",
        "remarks",
    ),
    edit=(
        "pay_grade_id",
        "step_no",
        "basic_poisha",
        "personal_pay_poisha",
        "order_no",
        "order_date",
        "effective_from",
        "remarks",
    ),
    required=("employee_id", "pay_grade_id", "step_no", "fixation_kind", "effective_from"),
    actions={
        "issue": Action(perm="approve", set={"status": "issued"}),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)

BATCHES = Register(
    resource=FIXATION,
    table="pay_fixation_batches",
    source=(
        "SELECT t.*, (SELECT count(*) FROM hr.pay_fixations f WHERE f.batch_id = t.id) AS fixations"
        " FROM hr.pay_fixation_batches t"
    ),
    fields={
        "kind": F("batch_kind", "text"),
        "status": F("status", "text"),
        "run_date": F("run_date", "date", sortable=True),
        "code": F("batch_code", "text", sortable=True),
    },
    text=("batch_code", "description"),
    sort="-run_date",
    actions={
        "issue": Action(perm="approve", set={"status": "issued"}),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)

SCALE_MAPPINGS = Register(
    resource=FIXATION,
    table="pay_scale_mappings",
    source=(
        "SELECT t.*, fs.scale_code AS from_scale_code, ts.scale_code AS to_scale_code"
        " FROM hr.pay_scale_mappings t JOIN hr.pay_scales fs ON fs.id = t.from_scale_id"
        " JOIN hr.pay_scales ts ON ts.id = t.to_scale_id"
    ),
    fields={
        "from_scale": F("from_scale_id", "uuid"),
        "to_scale": F("to_scale_id", "uuid"),
        "from_grade": F("from_grade_no", "int", sortable=True),
    },
    text=("from_scale_code", "to_scale_code"),
    sort="from_grade",
    create=("from_scale_id", "from_grade_no", "from_step_no", "to_scale_id", "to_grade_no", "to_step_no"),
    edit=("to_grade_no", "to_step_no"),
    required=("from_scale_id", "from_grade_no", "from_step_no", "to_scale_id", "to_grade_no", "to_step_no"),
)

DUE_INCREMENTS = ListSpec(
    source=table("hr", "v_due_increments"),
    fields={
        "employee": F("employee_id", "uuid"),
        "employee_no": F("employee_no", "text", sortable=True),
        "grade": F("grade_no", "int", sortable=True),
        "note": F("eligibility_note", "text"),
        "next_date": F("next_increment_date", "date", sortable=True),
    },
    text_columns=("employee_no", "employee_name_en"),
    default_sort="employee_no",
    key="employee_id",
)
PROMOTIONS_WITHOUT_FIXATION = ListSpec(
    source=table("hr", "v_joined_promotions_without_fixation"),
    fields={
        "employee": F("employee_id", "uuid"),
        "employee_no": F("employee_no", "text", sortable=True),
        "joined_on": F("joined_on", "date", sortable=True),
    },
    text_columns=("employee_no", "employee_name_en", "order_no"),
    default_sort="-joined_on",
    key="promotion_order_id",
)

_STEP_BASIC: LiteralString = (
    "SELECT basic_poisha FROM hr.pay_grade_steps WHERE pay_grade_id = %s AND step_no = %s"
)


async def _step_basic(conn: AsyncConnection[Any], grade_id: Any, step_no: Any) -> int:
    basic = await fetch_val(conn, _STEP_BASIC, (grade_id, step_no))
    if basic is None:
        raise AppError(422, "rule_violation", f"Step {step_no} does not exist in this pay grade.")
    return int(basic)


async def create_fixation(conn: AsyncConnection[Any], body: Mapping[str, Any]) -> dict[str, Any]:
    """A single draft; the basic is the basic of the grade's step (the database checks it)."""
    data = dict(body)
    if data.get("pay_grade_id") and data.get("step_no") is not None:
        data["basic_poisha"] = await _step_basic(conn, data["pay_grade_id"], data["step_no"])
    return await eng.create_row(conn, FIXATIONS, data)


async def update_fixation(
    conn: AsyncConnection[Any], record_id: Any, body: Mapping[str, Any]
) -> dict[str, Any]:
    data = dict(body)
    if "pay_grade_id" in data or "step_no" in data:
        current = await eng.get_row(conn, FIXATIONS, record_id)
        grade = data.get("pay_grade_id", current["pay_grade_id"])
        step = data.get("step_no", current["step_no"])
        data["basic_poisha"] = await _step_basic(conn, grade, step)
    return await eng.update_row(conn, FIXATIONS, record_id, data)


async def _proposed(conn: AsyncConnection[Any], query: LiteralString, params: Any) -> dict[str, Any]:
    await eng.require(conn, FIXATION, "create")
    new_id = await fetch_val(conn, query, params)
    return await eng.get_row(conn, FIXATIONS, new_id)


async def propose_initial(
    conn: AsyncConnection[Any],
    employee_id: Any,
    grade_no: int,
    step_no: int | None,
    effective_from: date | None,
) -> dict[str, Any]:
    return await _proposed(
        conn,
        "SELECT hr.propose_initial_fixation(%s, %s::smallint, coalesce(%s, 1)::smallint, %s)",
        (employee_id, grade_no, step_no, effective_from),
    )


async def propose_promotion(conn: AsyncConnection[Any], order_id: Any) -> dict[str, Any]:
    return await _proposed(conn, "SELECT hr.propose_promotion_fixation(%s)", (order_id,))


async def propose_punishment(
    conn: AsyncConnection[Any], punishment_id: Any, grade_no: int, step_no: int
) -> dict[str, Any]:
    return await _proposed(
        conn,
        "SELECT hr.propose_punishment_fixation(%s, %s::smallint, %s::smallint)",
        (punishment_id, grade_no, step_no),
    )


_LATEST_BATCH: LiteralString = (
    "SELECT id FROM hr.pay_fixation_batches WHERE batch_kind = %s AND created_by = hr.current_user_id()"
    " ORDER BY created_at DESC, id DESC LIMIT 1"
)


def _counts(items: list[dict[str, Any]]) -> dict[str, int]:
    out: dict[str, int] = {}
    for r in items:
        out[r["outcome"]] = out.get(r["outcome"], 0) + 1
    return out


async def increment_run(conn: AsyncConnection[Any], increment_date: date, dry_run: bool) -> dict[str, Any]:
    await long_statement(conn)
    items = await fetch_all(
        conn,
        "SELECT r.*, e.employee_no FROM hr.run_annual_increments(%s, %s) r"
        " LEFT JOIN hr.employees e ON e.id = r.employee_id ORDER BY e.employee_no",
        (increment_date, dry_run),
    )
    out: dict[str, Any] = {"dry_run": dry_run, "counts": _counts(items)}
    if dry_run:
        out["items"] = items
    else:
        out["batch_id"] = await fetch_val(conn, _LATEST_BATCH, ("annual_increment",))
    return out


async def propose_scale_change(
    conn: AsyncConnection[Any], to_scale_id: Any, effective_from: date
) -> dict[str, Any]:
    await long_statement(conn)
    items = await fetch_all(
        conn,
        "SELECT r.*, e.employee_no FROM hr.propose_pay_scale_change(%s, %s) r"
        " LEFT JOIN hr.employees e ON e.id = r.employee_id ORDER BY e.employee_no",
        (to_scale_id, effective_from),
    )
    batch = await fetch_val(conn, _LATEST_BATCH, ("national_pay_scale",))
    return {"batch_id": batch, "counts": _counts(items), "items": items}


async def batch_with_fixations(conn: AsyncConnection[Any], batch_id: Any) -> dict[str, Any]:
    batch = await eng.get_row(conn, BATCHES, batch_id)
    batch["fixations"] = await rows(
        conn,
        "SELECT * FROM (" + FIXATIONS.source + ") f WHERE f.batch_id = %s ORDER BY f.employee_no",
        (batch_id,),
    )
    return batch


async def pay_on(conn: AsyncConnection[Any], employee_id: Any, on: date) -> dict[str, Any]:
    await eng.require(conn, FIXATION, "view")
    row = await fetch_one(
        conn,
        "SELECT p.*, g.grade_no FROM hr.pay_on(%s, %s) p LEFT JOIN hr.pay_grades g ON g.id = p.pay_grade_id"
        " WHERE p.id IS NOT NULL",
        (employee_id, on),
    )
    if row is None:
        raise AppError(404, "not_found", "The employee has no issued pay fixation on that date.")
    return with_version(row)


# --- B. Payrolls, entities, bank accounts ---------------------------------------------------

PAYROLLS = Register(
    resource=PAYROLL,
    table="payrolls",
    source="SELECT t.* FROM hr.payrolls t",
    fields={"code": F("payroll_code", "text", sortable=True), "active": F("is_active", "bool")},
    text=("payroll_code", "name_en"),
    sort="code",
    create=("payroll_code", "name_en", "staff_categories", "class_codes", "sort_order"),
    edit=("name_en", "staff_categories", "class_codes", "sort_order", "is_active"),
    required=("payroll_code", "name_en", "staff_categories"),
)

PAY_ENTITIES = Register(
    resource=PAYROLL,
    table="pay_entities",
    source=(
        "SELECT t.*, o.name_en AS office_name_en FROM hr.pay_entities t"
        " LEFT JOIN hr.offices o ON o.id = t.office_id"
    ),
    fields={
        "code": F("entity_code", "text", sortable=True),
        "kind": F("entity_kind", "text"),
        "office": F("office_id", "uuid"),
        "active": F("is_active", "bool"),
    },
    text=("entity_code", "name_en"),
    sort="code",
    create=("entity_code", "name_en", "entity_kind", "office_id"),
    edit=("name_en", "office_id", "is_active"),
    required=("entity_code", "name_en", "entity_kind"),
)

EMPLOYEE_PAY_ENTITIES = Register(
    resource=PAYROLL,
    table="employee_pay_entities",
    source=(
        "SELECT t.*, " + EMP + ", pe.entity_code, pe.name_en AS entity_name_en"
        " FROM hr.employee_pay_entities t JOIN hr.pay_entities pe ON pe.id = t.pay_entity_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "kind": F("entity_kind", "text"),
        "effective_from": F("effective_from", "date", sortable=True),
    },
    text=(*EMP_TEXT, "entity_code"),
    sort="-effective_from",
    create=("employee_id", "pay_entity_id", "entity_kind", "effective_from"),
    edit=("effective_to",),
    required=("employee_id", "pay_entity_id", "entity_kind", "effective_from"),
)

_BANK_ACCOUNTS: LiteralString = (
    "SELECT id, employee_id, bank_name, branch_name, account_last4, routing_no, effective_from,"
    " effective_to, created_at, updated_at"
    " FROM hr.employee_bank_accounts WHERE employee_id = %s ORDER BY effective_from DESC"
)


async def bank_accounts(conn: AsyncConnection[Any], employee_id: Any) -> list[dict[str, Any]]:
    await eng.require(conn, PAYROLL, "view")
    return await rows(conn, _BANK_ACCOUNTS, (employee_id,))


async def set_bank_account(
    conn: AsyncConnection[Any],
    employee_id: Any,
    bank: str,
    branch: str | None,
    account_no: str,
    routing: str | None,
    effective_from: date,
) -> dict[str, Any]:
    """hr.set_bank_account encrypts the number with the session key; only the last 4 are
    returned. The number is a bound parameter and is never logged."""
    new_id = await fetch_val(
        conn,
        "SELECT hr.set_bank_account(%s, %s, %s, %s, %s, %s)",
        (employee_id, bank, branch, account_no, routing, effective_from),
    )
    row = await fetch_one(
        conn,
        "SELECT id, employee_id, bank_name, branch_name, account_last4, routing_no, effective_from,"
        " effective_to, created_at, updated_at FROM hr.employee_bank_accounts WHERE id = %s",
        (new_id,),
    )
    assert row is not None  # noqa: S101
    return with_version(row)


async def payroll_for(conn: AsyncConnection[Any], employee_id: Any, on: date) -> dict[str, Any]:
    await eng.require(conn, PAYROLL, "view")
    try:
        async with conn.transaction():
            payroll_id = await fetch_val(conn, "SELECT hr.payroll_for(%s, %s)", (employee_id, on))
    except psycopg.errors.CardinalityViolation as exc:
        raise AppError(
            422,
            "payroll_not_unique",
            exc.diag.message_primary or "The employee does not match exactly one payroll.",
        ) from None
    return await eng.get_row(conn, PAYROLLS, payroll_id)


# --- C. Components, versions, formulas ------------------------------------------------------

COMPONENTS = Register(
    resource=PAYROLL,
    table="pay_components",
    source=(
        "SELECT pc.*, v.version_id, v.effective_from, v.effective_to, v.calc_type, v.fixed_poisha,"
        " v.rate_bps, v.base_component_code, v.formula, v.processing_order, v.frequency, v.pay_months,"
        " v.rounding_mode, v.rounding_step_poisha, v.proration, v.override_level, v.min_poisha,"
        " v.max_poisha, v.depends_on"
        " FROM hr.pay_components pc JOIN hr.v_pay_component_catalogue v ON v.component_id = pc.id"
    ),
    fields={
        "code": F("component_code", "text", sortable=True),
        "kind": F("component_kind", "text"),
        "calc_type": F("calc_type", "text"),
        "active": F("is_active", "bool"),
        "order": F("payslip_order", "int", sortable=True),
        "processing_order": F("processing_order", "int", sortable=True),
    },
    text=("component_code", "name_en", "report_group"),
    sort="order,code",
    create=(
        "component_code",
        "name_en",
        "name_bn",
        "component_kind",
        "is_taxable",
        "payslip_order",
        "report_group",
    ),
    edit=("name_en", "name_bn", "payslip_order", "is_taxable", "report_group"),
    required=("component_code", "name_en", "component_kind"),
    actions={"deactivate": Action(perm="edit", set={"is_active": False})},
)

VERSION_FIELDS = (
    "effective_from",
    "calc_type",
    "fixed_poisha",
    "rate_bps",
    "base_component_code",
    "formula",
    "processing_order",
    "frequency",
    "pay_months",
    "rounding_mode",
    "rounding_step_poisha",
    "proration",
    "override_level",
    "min_poisha",
    "max_poisha",
)
VERSION_EDITABLE = tuple(f for f in VERSION_FIELDS if f != "effective_from")


async def component_detail(conn: AsyncConnection[Any], component_id: Any) -> dict[str, Any]:
    await eng.require(conn, PAYROLL, "view")
    comp = await eng.get_row(conn, COMPONENTS, component_id)
    comp["versions"] = await rows(
        conn,
        "SELECT v.*, EXISTS (SELECT 1 FROM hr.pay_run_lines l WHERE l.component_version_id ="
        " v.id) AS used_by_run"
        " FROM hr.pay_component_versions v WHERE v.component_id = %s ORDER BY v.effective_from DESC",
        (component_id,),
    )
    comp["dependencies"] = [
        r["depends_on_code"]
        for r in await fetch_all(
            conn,
            "SELECT depends_on_code FROM hr.pay_component_dependencies WHERE component_id = %s ORDER BY 1",
            (component_id,),
        )
    ]
    comp["used_by"] = [
        r["component_code"]
        for r in await fetch_all(
            conn,
            "SELECT pc.component_code FROM hr.pay_component_dependencies d"
            " JOIN hr.pay_components pc ON pc.id = d.component_id"
            " JOIN hr.pay_components me ON me.component_code = d.depends_on_code"
            " WHERE me.id = %s ORDER BY 1",
            (component_id,),
        )
    ]
    return comp


async def add_version(
    conn: AsyncConnection[Any], component_id: Any, body: Mapping[str, Any]
) -> dict[str, Any]:
    """A new version from effective_from; the open version ends the day before (its
    effective_to, exclusive, becomes effective_from)."""
    await eng.require(conn, PAYROLL, "edit")
    data = eng._scalars(body, VERSION_FIELDS, ("effective_from", "calc_type", "processing_order"))  # noqa: SLF001
    await conn.execute(
        "UPDATE hr.pay_component_versions SET effective_to = %s"
        " WHERE component_id = %s AND effective_to IS NULL AND effective_from < %s",
        (data["effective_from"], component_id, data["effective_from"]),
    )
    row = await insert(
        conn,
        ("hr", "pay_component_versions"),
        {**data, "component_id": component_id},
        (*VERSION_FIELDS, "component_id"),
    )
    return row


async def update_version(
    conn: AsyncConnection[Any], version_id: Any, body: Mapping[str, Any]
) -> dict[str, Any]:
    await eng.require(conn, PAYROLL, "edit")
    used = await fetch_val(
        conn, "SELECT EXISTS (SELECT 1 FROM hr.pay_run_lines WHERE component_version_id = %s)", (version_id,)
    )
    if used:
        raise AppError(
            409,
            "version_in_use",
            "This version is used by a pay run; add a new version from a later date instead.",
        )
    version = body.get("version")
    if not isinstance(version, str):
        raise AppError(422, "invalid_input", "version is required.", {"field": "version"})
    changes = eng._scalars(body, VERSION_EDITABLE, ())  # noqa: SLF001
    return await apply_update(
        conn, ("hr", "pay_component_versions"), version_id, version, changes, set(VERSION_EDITABLE)
    )


async def formula_variables(conn: AsyncConnection[Any]) -> list[dict[str, Any]]:
    await eng.require(conn, PAYROLL, "view")
    variables = await fetch_all(
        conn,
        "SELECT variable_code AS code, description, 'variable' AS kind FROM hr.formula_variables ORDER BY 1",
    )
    comps = await fetch_all(
        conn,
        "SELECT component_code AS code, name_en AS description, 'component' AS kind FROM hr.pay_components"
        " WHERE is_active ORDER BY 1",
    )
    return [*variables, *comps]


async def check_formula(conn: AsyncConnection[Any], formula: str) -> dict[str, Any]:
    await eng.require(conn, PAYROLL, "view")
    try:
        async with conn.transaction():
            names = await fetch_val(conn, "SELECT hr.validate_formula(%s)", (formula,))
    except psycopg.Error as exc:
        if (exc.sqlstate or "").startswith(("22", "P0", "42")):
            return {"valid": False, "message": exc.diag.message_primary or "invalid formula"}
        raise
    return {"valid": True, "names": list(names or [])}


async def try_formula(conn: AsyncConnection[Any], formula: str, values: Mapping[str, Any]) -> dict[str, Any]:
    await eng.require(conn, PAYROLL, "view")
    try:
        async with conn.transaction():
            result = await fetch_val(conn, "SELECT hr.eval_formula(%s, %s)", (formula, Jsonb(dict(values))))
    except psycopg.Error as exc:
        if (exc.sqlstate or "").startswith(("22", "P0", "42")):
            raise AppError(422, "invalid_formula", exc.diag.message_primary or "invalid formula") from None
        raise
    value: Any = result
    if isinstance(result, Decimal):
        value = int(result) if result == result.to_integral_value() else str(result)
    return {"value": value}


# --- D. Groups and assignments --------------------------------------------------------------

PAY_GROUPS = Register(
    resource=PAYROLL,
    table="pay_groups",
    source=("SELECT t.*, p.payroll_code FROM hr.pay_groups t JOIN hr.payrolls p ON p.id = t.payroll_id"),
    fields={
        "code": F("group_code", "text", sortable=True),
        "payroll": F("payroll_id", "uuid"),
        "active": F("is_active", "bool"),
    },
    text=("group_code", "name_en"),
    sort="code",
    create=("group_code", "name_en", "payroll_id"),
    edit=("name_en", "is_active"),
    required=("group_code", "name_en", "payroll_id"),
)

GROUP_RULE_FIELDS = (
    "grade_from",
    "grade_to",
    "class_codes",
    "office_levels",
    "gender",
    "designation_codes",
    "effective_from",
    "effective_to",
)
GROUP_RULES = Register(
    resource=PAYROLL,
    table="pay_group_rules",
    source="SELECT t.* FROM hr.pay_group_rules t",
    fields={"group": F("group_id", "uuid"), "effective_from": F("effective_from", "date", sortable=True)},
    text=(),
    sort="-effective_from",
    create=("group_id", *GROUP_RULE_FIELDS),
    edit=GROUP_RULE_FIELDS,
    required=("group_id", "effective_from"),
)

_GROUP_COMPONENTS: LiteralString = (
    "SELECT gc.*, pc.component_code, pc.name_en AS component_name_en, pc.component_kind, v.override_level"
    " FROM hr.pay_group_components gc JOIN hr.pay_components pc ON pc.id = gc.component_id"
    " LEFT JOIN hr.v_pay_component_catalogue v ON v.component_id = pc.id"
    " WHERE gc.group_id = %s ORDER BY pc.payslip_order, pc.component_code"
)


async def group_components(conn: AsyncConnection[Any], group_id: Any) -> list[dict[str, Any]]:
    await eng.require(conn, PAYROLL, "view")
    return await rows(conn, _GROUP_COMPONENTS, (group_id,))


async def set_group_components(
    conn: AsyncConnection[Any], group_id: Any, items: list[Mapping[str, Any]]
) -> list[dict[str, Any]]:
    """Adds the components sent or updates their overrides; components not sent are kept
    (rakub_app has no DELETE). The database refuses an override the version does not allow."""
    await eng.require(conn, PAYROLL, "edit")
    for item in items:
        await conn.execute(
            "INSERT INTO hr.pay_group_components (group_id, component_id, override_fixed_poisha,"
            " override_rate_bps)"
            " VALUES (%s, %s, %s, %s) ON CONFLICT (group_id, component_id) DO UPDATE SET"
            " override_fixed_poisha = EXCLUDED.override_fixed_poisha,"
            " override_rate_bps = EXCLUDED.override_rate_bps",
            (
                group_id,
                item["component_id"],
                item.get("override_fixed_poisha"),
                item.get("override_rate_bps"),
            ),
        )
    return await group_components(conn, group_id)


EMPLOYEE_COMPONENTS = Register(
    resource=PAYROLL,
    table="employee_pay_components",
    source=(
        "SELECT t.*, pc.component_code, pc.name_en AS component_name_en FROM hr.employee_pay_components t"
        " JOIN hr.pay_components pc ON pc.id = t.component_id"
    ),
    fields={
        "employee": F("employee_id", "uuid"),
        "effective_from": F("effective_from", "date", sortable=True),
    },
    text=("component_code",),
    sort="-effective_from",
    create=(
        "employee_id",
        "component_id",
        "override_fixed_poisha",
        "override_rate_bps",
        "effective_from",
        "reason",
    ),
    edit=("effective_to",),
    required=("employee_id", "component_id", "effective_from", "reason"),
)


async def employee_components_on(conn: AsyncConnection[Any], employee_id: Any, on: date) -> dict[str, Any]:
    await eng.require(conn, PAYROLL, "view")
    items = await rows(
        conn,
        "SELECT ec.*, pc.component_code, pc.name_en AS component_name_en, pc.component_kind, pc.payslip_order"
        " FROM hr.employee_components_on(%s, %s) ec JOIN hr.pay_components pc ON pc.id = ec.component_id"
        " ORDER BY pc.payslip_order, pc.component_code",
        (employee_id, on),
    )
    assignments = await rows(
        conn,
        "SELECT * FROM ("
        + EMPLOYEE_COMPONENTS.source
        + ") t WHERE t.employee_id = %s ORDER BY t.effective_from DESC",
        (employee_id,),
    )
    return {"date": on, "items": items, "assignments": assignments}


# --- E. Cycles, calendars, runs -------------------------------------------------------------

CYCLES = Register(
    resource=PAYROLL,
    table="pay_cycles",
    source="SELECT t.* FROM hr.pay_cycles t",
    fields={
        "code": F("cycle_code", "text", sortable=True),
        "kind": F("cycle_kind", "text"),
        "active": F("is_active", "bool"),
    },
    text=("cycle_code", "name_en"),
    sort="code",
    create=("cycle_code", "cycle_kind", "name_en"),
    edit=("name_en", "is_active"),
    required=("cycle_code", "cycle_kind", "name_en"),
)

CALENDARS = Register(
    resource=PAYROLL,
    table="pay_calendars",
    source=(
        "SELECT t.*, c.cycle_code, c.cycle_kind FROM hr.pay_calendars t JOIN hr.pay_cycles c"
        " ON c.id = t.cycle_id"
    ),
    fields={
        "cycle": F("cycle_id", "uuid"),
        "period": F("period_key", "text", sortable=True),
        "start": F("period_start", "date", sortable=True),
        "closed": F("is_closed", "bool"),
    },
    text=("period_key", "cycle_code"),
    sort="-start",
    create=("cycle_id", "period_key", "period_start", "period_end", "pay_date"),
    edit=("period_start", "period_end", "pay_date", "is_closed"),
    required=("cycle_id", "period_key", "period_start", "period_end", "pay_date"),
)

RUNS = Register(
    resource=PAYROLL,
    table="pay_runs",
    source=(
        "SELECT r.*, s.payroll_code, s.period_key, s.employees, s.held, s.gross_poisha, s.deductions_poisha,"
        " s.net_poisha, s.employer_poisha, p.name_en AS payroll_name_en, c.period_start, c.period_end,"
        " c.pay_date, o.name_en AS office_scope_name_en, cu.username AS created_by_username"
        " FROM hr.pay_runs r JOIN hr.v_pay_run_summary s ON s.run_id = r.id"
        " JOIN hr.payrolls p ON p.id = r.payroll_id JOIN hr.pay_calendars c ON c.id = r.calendar_id"
        " LEFT JOIN hr.offices o ON o.id = r.office_scope_id"
        " LEFT JOIN hr.app_users cu ON cu.id = r.created_by"
    ),
    fields={
        "payroll": F("payroll_id", "uuid"),
        "calendar": F("calendar_id", "uuid"),
        "status": F("status", "text"),
        "run_no": F("run_no", "text", sortable=True),
        "period": F("period_key", "text", sortable=True),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=("run_no", "payroll_code", "period_key"),
    sort="-created",
    create=("payroll_id", "calendar_id", "office_scope_id", "component_codes"),
    required=("payroll_id", "calendar_id"),
    actions={
        "approve": Action(perm="approve", set={"status": "approved"}),
        "finalise": Action(perm="approve", set={"status": "finalised"}),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)

ALLOWED_ACTIONS = {
    "draft": ["calculate", "cancel"],
    "calculated": ["recalculate", "reset", "approve"],
    "approved": ["reset", "finalise"],
    "finalised": [],
    "cancelled": [],
}


def _with_actions(run: dict[str, Any]) -> dict[str, Any]:
    run["allowed_actions"] = ALLOWED_ACTIONS.get(run["status"], [])
    return run


async def get_run(conn: AsyncConnection[Any], run_id: Any) -> dict[str, Any]:
    await eng.require(conn, PAYROLL, "view")
    run = await eng.get_row(conn, RUNS, run_id)
    summary = await fetch_one(
        conn, "SELECT component_totals FROM hr.v_pay_run_summary WHERE run_id = %s", (run_id,)
    )
    run["component_totals"] = summary["component_totals"] if summary else {}
    return _with_actions(run)


def _check_version(row: Mapping[str, Any], version: Any) -> None:
    if not isinstance(version, str):
        raise AppError(422, "invalid_input", "version is required.", {"field": "version"})
    current = version_of(row)
    if current != version:
        raise AppError(
            409,
            "stale_version",
            "The record was changed by someone else. Reload it and try again.",
            {"current_version": current},
        )


async def run_step(
    conn: AsyncConnection[Any], run_id: Any, step: str, body: Mapping[str, Any]
) -> dict[str, Any]:
    """calculate / reset / recalculate (database functions) or approve / finalise / cancel
    (status changes checked by the pay run trigger: the creator cannot approve or finalise)."""
    if step in ("approve", "finalise", "cancel"):
        if step == "finalise":
            await long_statement(conn)
        await eng.run_action(conn, RUNS, run_id, step, {"version": body.get("version")})
        return await get_run(conn, run_id)
    await eng.require(conn, PAYROLL, "edit")
    run = await eng.get_row(conn, RUNS, run_id)
    _check_version(run, body.get("version"))
    if step == "calculate":
        await long_statement(conn)
        processed = await fetch_val(conn, "SELECT hr.calculate_pay_run(%s)", (run_id,))
    elif step == "reset":
        await conn.execute("SELECT hr.reset_pay_run(%s)", (run_id,))
        processed = None
    elif step == "recalculate":
        codes = body.get("component_codes")
        if not isinstance(codes, list) or not codes or not all(isinstance(c, str) for c in codes):
            raise AppError(
                422,
                "invalid_input",
                "component_codes must be a list of component codes.",
                {"field": "component_codes"},
            )
        await long_statement(conn)
        processed = await fetch_val(conn, "SELECT hr.recalculate_components(%s, %s)", (run_id, codes))
    else:
        raise AppError(404, "not_found", f"Unknown step '{step}'.")
    out = await get_run(conn, run_id)
    out["processed"] = processed
    return out


_RUN_EMPLOYEES_SQL: LiteralString = (
    "SELECT re.*, e.employee_no, (SELECT n.name_en FROM hr.employee_names n WHERE"
    " n.employee_id = re.employee_id"
    " AND n.effective_to IS NULL ORDER BY n.effective_from DESC LIMIT 1) AS employee_name_en,"
    " d.short_name AS designation_short_name, o.name_en AS office_name_en"
    " FROM hr.pay_run_employees re JOIN hr.employees e ON e.id = re.employee_id"
    " JOIN hr.designations d ON d.id = re.designation_id JOIN hr.offices o ON o.id = re.office_id"
)
RUN_EMPLOYEE_REG = Register(
    resource=PAYROLL,
    table="pay_run_employees",
    source=_RUN_EMPLOYEES_SQL,
    fields={
        "run": F("run_id", "uuid"),
        "employee": F("employee_id", "uuid"),
        "employee_no": F("employee_no", "text", sortable=True),
        "employee_name": F("employee_name_en", "text", sortable=True),
        "held": F("held", "bool"),
        "office": F("office_id", "uuid"),
        "designation": F("designation_id", "uuid"),
        "net": F("net_poisha", "money", sortable=True),
    },
    text=("employee_no", "employee_name_en"),
    sort="employee_no",
)


async def run_employee_detail(conn: AsyncConnection[Any], run_id: Any, employee_id: Any) -> dict[str, Any]:
    await eng.require(conn, PAYROLL, "view")
    head = await fetch_one(
        conn,
        "SELECT * FROM (" + _RUN_EMPLOYEES_SQL + ") x WHERE x.run_id = %s AND x.employee_id = %s",
        (run_id, employee_id),
    )
    if head is None:
        raise AppError(404, "not_found", "The employee is not in this pay run.")
    out = with_version(head)
    out["lines"] = await rows(
        conn,
        "SELECT l.*, pc.component_code, pc.name_en AS component_name_en, pc.component_kind, pc.payslip_order"
        " FROM hr.pay_run_lines l JOIN hr.pay_components pc ON pc.id = l.component_id"
        " WHERE l.run_employee_id = %s ORDER BY pc.payslip_order, pc.component_code",
        (head["id"],),
    )
    return out


async def exceptions(conn: AsyncConnection[Any], run_id: Any) -> list[dict[str, Any]]:
    await eng.require(conn, PAYROLL, "view")
    return await fetch_all(
        conn,
        "SELECT * FROM hr.v_pay_run_exceptions WHERE run_id = %s ORDER BY exception_kind, employee_no",
        (run_id,),
    )


async def component_totals(conn: AsyncConnection[Any], run_id: Any) -> list[dict[str, Any]]:
    await eng.require(conn, PAYROLL, "view")
    return await fetch_all(
        conn,
        "SELECT pc.component_code, pc.name_en AS component_name_en, pc.component_kind, pc.payslip_order,"
        " count(*)::integer AS employees, sum(l.amount_poisha)::bigint AS total_poisha"
        " FROM hr.pay_run_employees re JOIN hr.pay_run_lines l ON l.run_employee_id = re.id"
        " JOIN hr.pay_components pc ON pc.id = l.component_id WHERE re.run_id = %s"
        " GROUP BY pc.component_code, pc.name_en, pc.component_kind, pc.payslip_order"
        " ORDER BY pc.payslip_order, pc.component_code",
        (run_id,),
    )


# Inputs --------------------------------------------------------------------------------------

_INPUTS: LiteralString = (
    "SELECT i.*, e.employee_no, pc.component_code, pc.name_en AS component_name_en"
    " FROM hr.pay_run_inputs i JOIN hr.employees e ON e.id = i.employee_id"
    " JOIN hr.pay_components pc ON pc.id = i.component_id WHERE i.run_id = %s"
    " ORDER BY e.employee_no, pc.component_code"
)
_UPSERT_INPUT: LiteralString = (
    "INSERT INTO hr.pay_run_inputs (run_id, employee_id, component_id, amount_poisha) VALUES (%s, %s, %s, %s)"
    " ON CONFLICT (run_id, employee_id, component_id) DO UPDATE SET amount_poisha = EXCLUDED.amount_poisha"
)


async def inputs(conn: AsyncConnection[Any], run_id: Any) -> list[dict[str, Any]]:
    await eng.require(conn, PAYROLL, "view")
    return await rows(conn, _INPUTS, (run_id,))


async def save_inputs(
    conn: AsyncConnection[Any], run_id: Any, items: list[Mapping[str, Any]]
) -> list[dict[str, Any]]:
    await eng.require(conn, PAYROLL, "edit")
    for item in items:
        await conn.execute(
            _UPSERT_INPUT, (run_id, item["employee_id"], item["component_id"], item["amount_poisha"])
        )
    return await inputs(conn, run_id)


def taka_to_poisha(text: str) -> int:
    """'1234.5' -> 123450 exactly; more than 2 decimals, a sign or a non-number is refused."""
    s = text.strip().replace(",", "")
    try:
        value = Decimal(s)
    except InvalidOperation:
        raise ValueError("not a number") from None
    if not value.is_finite() or value < 0:
        raise ValueError("must be zero or more")
    exponent = value.as_tuple().exponent
    if isinstance(exponent, int) and exponent < -2:
        raise ValueError("more than 2 decimals")
    return int(value * 100)


async def import_inputs(conn: AsyncConnection[Any], run_id: Any, text: str, commit: bool) -> dict[str, Any]:
    """CSV with columns employee_no, component_code, amount_taka. Nothing is saved when any
    row has an error."""
    await eng.require(conn, PAYROLL, "edit")
    reader = csv.DictReader(io.StringIO(text))
    need = {"employee_no", "component_code", "amount_taka"}
    if reader.fieldnames is None or not need <= {f.strip() for f in reader.fieldnames}:
        raise AppError(
            422, "invalid_csv", "The CSV needs the columns employee_no, component_code, amount_taka."
        )
    results: list[dict[str, Any]] = []
    good: list[tuple[Any, Any, int]] = []
    for n, raw in enumerate(reader, start=2):
        rec = {k.strip(): (v or "").strip() for k, v in raw.items() if k}
        res: dict[str, Any] = {"line": n, **{k: rec.get(k, "") for k in need}}
        problems: list[str] = []
        emp = await fetch_val(
            conn, "SELECT id FROM hr.employees WHERE employee_no = %s", (rec.get("employee_no"),)
        )
        if emp is None:
            problems.append("unknown employee_no")
        comp = await fetch_val(
            conn,
            "SELECT pc.id FROM hr.pay_components pc WHERE pc.component_code = %s AND EXISTS ("
            " SELECT 1 FROM hr.pay_component_versions v WHERE v.component_id = pc.id AND"
            " v.calc_type = 'input')",
            (rec.get("component_code"),),
        )
        if comp is None:
            problems.append("unknown or not an input component_code")
        try:
            amount = taka_to_poisha(rec.get("amount_taka", ""))
        except ValueError as exc:
            problems.append(f"amount_taka {exc}")
            amount = None
        res["amount_poisha"] = amount
        res["errors"] = problems
        results.append(res)
        if not problems and amount is not None:
            good.append((emp, comp, amount))
    errors = sum(1 for r in results if r["errors"])
    saved = 0
    if commit and errors == 0:
        for emp, comp, amount in good:
            await conn.execute(_UPSERT_INPUT, (run_id, emp, comp, amount))
            saved += 1
    return {
        "committed": commit and errors == 0,
        "rows": len(results),
        "errors": errors,
        "saved": saved,
        "items": results,
    }


# Payslip ---------------------------------------------------------------------------------------

_PAYSLIP: LiteralString = (
    "SELECT * FROM hr.v_payslip WHERE run_id = %s AND employee_id = %s ORDER BY payslip_order, component_code"
)


def _slip(lines: list[dict[str, Any]]) -> dict[str, Any]:
    first = lines[0]
    head_keys = (
        "run_id",
        "run_no",
        "period_key",
        "period_start",
        "period_end",
        "pay_date",
        "employee_id",
        "employee_no",
        "employee_name_en",
        "designation_name_en",
        "office_name_en",
        "bank_last4",
        "held",
        "hold_reason",
        "gross_poisha",
        "deductions_poisha",
        "net_poisha",
        "net_taka",
    )
    out = {k: first.get(k) for k in head_keys}
    out["lines"] = [
        {
            k: line[k]
            for k in (
                "component_code",
                "component_name_en",
                "component_kind",
                "payslip_order",
                "amount_poisha",
                "amount_taka",
            )
        }
        for line in lines
    ]
    return out


async def payslip(conn: AsyncConnection[Any], run_id: Any, employee_id: Any) -> dict[str, Any]:
    await eng.require(conn, PAYROLL, "view")
    lines = await fetch_all(conn, _PAYSLIP, (run_id, employee_id))
    if not lines:
        raise AppError(404, "not_found", "No payslip for this employee in this run.")
    return _slip(lines)


# --- F. Receivables and payables ---------------------------------------------------------------

RECEIVABLES = Register(
    resource=PAYROLL,
    table="employee_receivables",
    source="SELECT t.*, " + EMP + " FROM hr.employee_receivables t" + JOIN_EMP,
    fields={
        **EMP_FIELDS,
        "kind": F("receivable_kind", "text"),
        "status": F("status", "text"),
        "start_month": F("start_month", "date", sortable=True),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=(*EMP_TEXT, "source_ref", "reason"),
    sort="-created",
    create=(
        "employee_id",
        "receivable_kind",
        "amount_poisha",
        "installment_poisha",
        "start_month",
        "source_ref",
        "reason",
    ),
    edit=("amount_poisha", "installment_poisha", "start_month", "source_ref", "reason"),
    required=(
        "employee_id",
        "receivable_kind",
        "amount_poisha",
        "installment_poisha",
        "start_month",
        "reason",
    ),
    actions={
        "approve": Action(perm="approve", set={"status": "approved"}),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)

PAYABLES = Register(
    resource=PAYROLL,
    table="employee_payables",
    source="SELECT t.*, " + EMP + " FROM hr.employee_payables t" + JOIN_EMP,
    fields={
        **EMP_FIELDS,
        "kind": F("payable_kind", "text"),
        "status": F("status", "text"),
        "pay_via": F("pay_via", "text"),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=(*EMP_TEXT, "source_ref", "reason"),
    sort="-created",
    create=("employee_id", "payable_kind", "amount_poisha", "pay_via", "source_ref", "reason"),
    edit=("amount_poisha", "pay_via", "source_ref", "reason"),
    required=("employee_id", "payable_kind", "amount_poisha", "pay_via", "reason"),
    actions={
        "approve": Action(perm="approve", set={"status": "approved"}),
        "mark-paid": Action(perm="edit", set={"status": "paid"}, ask=("paid_on",), required=("paid_on",)),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)


async def mark_paid(conn: AsyncConnection[Any], payable_id: Any, body: Mapping[str, Any]) -> dict[str, Any]:
    row = await eng.get_row(conn, PAYABLES, payable_id)
    if row["pay_via"] not in ("bank", "cash"):
        raise AppError(
            422,
            "rule_violation",
            "Only a payable paid by bank or cash is marked paid here; payroll"
            " payables are paid by the pay run.",
        )
    return await eng.run_action(conn, PAYABLES, payable_id, "mark-paid", body)


async def employee_rows(conn: AsyncConnection[Any], reg: Register, employee_id: Any) -> list[dict[str, Any]]:
    await eng.require(conn, reg.resource, "view")
    return await rows(
        conn,
        "SELECT * FROM (" + reg.source + ") t WHERE t.employee_id = %s ORDER BY t.created_at DESC",
        (employee_id,),
    )


# --- G. Self-service -------------------------------------------------------------------------

_ME: LiteralString = "SELECT hr.current_employee_id()"


async def _me(conn: AsyncConnection[Any]) -> uuid.UUID:
    emp = await fetch_val(conn, _ME)
    if emp is None:
        raise AppError(404, "not_found", "Your user is not linked to an employee record.")
    return emp


async def my_payslips(conn: AsyncConnection[Any]) -> list[dict[str, Any]]:
    emp = await _me(conn)
    return await fetch_all(
        conn,
        "SELECT r.id AS run_id, r.run_no, c.period_key, c.period_start, c.period_end, c.pay_date,"
        " re.gross_poisha, re.deductions_poisha, re.net_poisha, re.held"
        " FROM hr.pay_run_employees re JOIN hr.pay_runs r ON r.id = re.run_id"
        " JOIN hr.pay_calendars c ON c.id = r.calendar_id"
        " WHERE re.employee_id = %s AND r.status = 'finalised' ORDER BY c.period_end DESC, r.run_no DESC",
        (emp,),
    )


async def my_payslip(conn: AsyncConnection[Any], run_id: Any) -> dict[str, Any]:
    emp = await _me(conn)
    lines = await fetch_all(
        conn,
        "SELECT v.* FROM hr.v_payslip v JOIN hr.pay_runs r ON r.id = v.run_id AND r.status = 'finalised'"
        " WHERE v.run_id = %s AND v.employee_id = %s ORDER BY v.payslip_order, v.component_code",
        (run_id, emp),
    )
    if not lines:
        raise AppError(404, "not_found", "No finalised payslip for you in this run.")
    return _slip(lines)


async def my_pay_history(conn: AsyncConnection[Any]) -> list[dict[str, Any]]:
    emp = await _me(conn)
    return await rows(
        conn,
        "SELECT f.id, f.fixation_kind, g.grade_no, f.step_no, f.basic_poisha,"
        " f.personal_pay_poisha, f.order_no,"
        " f.order_date, f.effective_from, f.effective_to, f.created_at, f.updated_at"
        " FROM hr.pay_fixations f JOIN hr.pay_grades g ON g.id = f.pay_grade_id"
        " WHERE f.employee_id = %s AND f.status = 'issued' ORDER BY f.effective_from DESC",
        (emp,),
    )


async def my_rows(conn: AsyncConnection[Any], which: str) -> list[dict[str, Any]]:
    emp = await _me(conn)
    if which == "receivables":
        query: LiteralString = (
            "SELECT id, receivable_kind, amount_poisha, recovered_poisha, installment_poisha, start_month,"
            " reason, status, created_at, updated_at FROM hr.employee_receivables"
            " WHERE employee_id = %s AND status <> 'cancelled' ORDER BY created_at DESC"
        )
    else:
        query = (
            "SELECT id, payable_kind, amount_poisha, pay_via, reason, status, paid_on, created_at, updated_at"
            " FROM hr.employee_payables WHERE employee_id = %s AND status <> 'cancelled' ORDER BY"
            " created_at DESC"
        )
    return await rows(conn, query, (emp,))


_BY_COLUMN = {"group_id", "employee_id", "run_id"}


async def employee_rows_by(
    conn: AsyncConnection[Any], reg: Register, column: str, value: Any
) -> list[dict[str, Any]]:
    """Every row of a register whose `column` (one of a fixed set) equals value."""
    if column not in _BY_COLUMN:
        raise ValueError(column)
    await eng.require(conn, reg.resource, "view")
    query = sql.SQL("SELECT * FROM ({src}) t WHERE {col} = %s ORDER BY t.created_at").format(
        src=sql.SQL(reg.source), col=sql.Identifier("t", column)
    )
    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, (value,))
        return [with_version(r) for r in await cur.fetchall()]
