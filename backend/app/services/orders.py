"""Joining and release (spec 34): appointments, transfer orders, promotion orders and
charge handovers over the step-07 tables (migration 008).

The database enforces every rule (status transitions, maker-checker issuing, open-order
limit, posting changes on joining); this module only lists, reads, inserts drafts,
edits drafts and moves the status. One Kind describes each table.
"""

import uuid
from dataclasses import dataclass, field
from typing import Any, LiteralString

from psycopg import AsyncConnection, sql
from starlette.datastructures import QueryParams

from app.db import fetch_one, fetch_val
from app.errors import AppError
from app.fields import load_rules
from app.listing import F, ListSpec, run_list, subquery
from app.schemas.employees import EmployeeCreate
from app.services import employees
from app.updating import apply_update, with_version


@dataclass(frozen=True, slots=True)
class Kind:
    key: str
    table: str
    resource: str
    label: str
    source: LiteralString  # SELECT ... over the table aliased x, with display columns
    fields: dict[str, F]
    text_columns: tuple[str, ...]
    create_fields: tuple[str, ...]
    edit_fields: frozenset[str]
    # Design conformance: values the design form does not ask for, filled on create when
    # not sent; key -> SELECT using %(name)s of the create fields (None when not sent).
    defaults: dict[str, LiteralString] = field(default_factory=dict)

    @property
    def spec(self) -> ListSpec:
        return ListSpec(
            source=subquery(sql.SQL(self.source)),  # constant text from this module
            fields=self.fields,
            text_columns=self.text_columns,
            default_sort="-order_date" if "order_date" in self.fields else "-handover_date",
        )


_APPT_FIELDS = (
    "order_no",
    "order_date",
    "candidate_name_en",
    "candidate_name_bn",
    "father_name_en",
    "address_text",
    "office_id",
    "department_id",
    "designation_id",
    "post_id",
    "class_id",
    "join_by_date",
    "comments",
)
_TRF_FIELDS = (
    "order_no",
    "order_date",
    "employee_id",
    "to_office_id",
    "to_department_id",
    "to_post_id",
    "to_designation_id",
    "reason",
    "release_order_no",
    "comments",
)
_PRO_FIELDS = (
    "order_no",
    "order_date",
    "employee_id",
    "to_designation_id",
    "to_post_id",
    "to_office_id",
    "to_department_id",
    "promotion_effective_date",
    "comments",
)
_HO_FIELDS = (
    "office_id",
    "post_id",
    "handed_over_by",
    "taken_over_by",
    "handover_date",
    "transfer_order_id",
    "promotion_order_id",
    "remarks",
)

APPOINTMENTS = Kind(
    key="appointments",
    table="appointments",
    resource="service_events",
    label="appointment",
    source=(
        "SELECT x.*, o.name_en AS office_name_en, dg.short_name AS designation_short_name,"
        " dg.name_en AS designation_name_en, p.name_en AS post_name_en, c.name_en AS class_name_en,"
        " e.employee_no"
        " FROM hr.appointments x"
        " JOIN hr.offices o ON o.id = x.office_id"
        " LEFT JOIN hr.designations dg ON dg.id = x.designation_id"
        " LEFT JOIN hr.posts p ON p.id = x.post_id"
        " LEFT JOIN hr.employee_classes c ON c.id = x.class_id"
        " LEFT JOIN hr.employees e ON e.id = x.employee_id"
    ),
    fields={
        "status": F("status", "text"),
        "office": F("office_id", "uuid"),
        "designation": F("designation_id", "uuid"),
        "order_no": F("order_no", "text", sortable=True),
        "order_date": F("order_date", "date", sortable=True),
        "join_by_date": F("join_by_date", "date", sortable=True),
        "candidate_name": F("candidate_name_en", "text", sortable=True),
    },
    text_columns=("order_no", "candidate_name_en", "candidate_name_bn"),
    create_fields=_APPT_FIELDS,
    edit_fields=frozenset(_APPT_FIELDS) - {"order_no"},
)

TRANSFERS = Kind(
    key="transfer-orders",
    table="transfer_orders",
    resource="transfers",
    label="transfer order",
    source=(
        "SELECT x.*,"
        " e.employee_no, (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e.id"
        " AND n.effective_from <= current_date"
        " AND (n.effective_to IS NULL OR current_date < n.effective_to)) AS employee_name_en,"
        " fo.name_en AS from_office_name_en, tof.name_en AS to_office_name_en,"
        " fd.short_name AS from_designation_short_name, td.short_name AS to_designation_short_name,"
        " tp.name_en AS to_post_name_en"
        " FROM hr.transfer_orders x"
        " JOIN hr.employees e ON e.id = x.employee_id"
        " LEFT JOIN hr.offices fo ON fo.id = x.from_office_id"
        " JOIN hr.offices tof ON tof.id = x.to_office_id"
        " LEFT JOIN hr.designations fd ON fd.id = x.from_designation_id"
        " LEFT JOIN hr.designations td ON td.id = x.to_designation_id"
        " JOIN hr.posts tp ON tp.id = x.to_post_id"
    ),
    fields={
        "status": F("status", "text"),
        "employee": F("employee_id", "uuid"),
        "from_office": F("from_office_id", "uuid"),
        "to_office": F("to_office_id", "uuid"),
        "order_no": F("order_no", "text", sortable=True),
        "order_date": F("order_date", "date", sortable=True),
        "release_date": F("release_date", "date", sortable=True),
        "joined_on": F("joined_on", "date", sortable=True),
        "action_date": F("action_date", "date", sortable=True),
        "employee_name": F("employee_name_en", "text", sortable=True),
    },
    text_columns=("order_no", "employee_no", "employee_name_en"),
    create_fields=_TRF_FIELDS,
    edit_fields=frozenset(_TRF_FIELDS) - {"order_no", "employee_id"},
    defaults={
        "to_post_id": "SELECT p.post_id FROM hr.employee_postings p"
        " WHERE p.employee_id = %(employee_id)s"
        " AND p.effective_from <= current_date"
        " AND (p.effective_to IS NULL OR current_date < p.effective_to)"
    },
)

PROMOTIONS = Kind(
    key="promotion-orders",
    table="promotion_orders",
    resource="promotions",
    label="promotion order",
    source=(
        "SELECT x.*,"
        " e.employee_no, (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e.id"
        " AND n.effective_from <= current_date"
        " AND (n.effective_to IS NULL OR current_date < n.effective_to)) AS employee_name_en,"
        " fo.name_en AS from_office_name_en, tof.name_en AS to_office_name_en,"
        " fd.short_name AS from_designation_short_name, td.short_name AS to_designation_short_name,"
        " tp.name_en AS to_post_name_en"
        " FROM hr.promotion_orders x"
        " JOIN hr.employees e ON e.id = x.employee_id"
        " LEFT JOIN hr.offices fo ON fo.id = x.from_office_id"
        " JOIN hr.offices tof ON tof.id = x.to_office_id"
        " LEFT JOIN hr.designations fd ON fd.id = x.from_designation_id"
        " JOIN hr.designations td ON td.id = x.to_designation_id"
        " JOIN hr.posts tp ON tp.id = x.to_post_id"
    ),
    fields={
        "status": F("status", "text"),
        "employee": F("employee_id", "uuid"),
        "to_office": F("to_office_id", "uuid"),
        "to_designation": F("to_designation_id", "uuid"),
        "order_no": F("order_no", "text", sortable=True),
        "order_date": F("order_date", "date", sortable=True),
        "release_date": F("release_date", "date", sortable=True),
        "joined_on": F("joined_on", "date", sortable=True),
        "employee_name": F("employee_name_en", "text", sortable=True),
    },
    text_columns=("order_no", "employee_no", "employee_name_en"),
    create_fields=_PRO_FIELDS,
    edit_fields=frozenset(_PRO_FIELDS) - {"order_no", "employee_id"},
    defaults={
        "order_date": "SELECT current_date",
        "to_post_id": "SELECT p.post_id FROM hr.employee_postings p WHERE p.employee_id = %(employee_id)s"
        " AND p.effective_from <= current_date"
        " AND (p.effective_to IS NULL OR current_date < p.effective_to)",
        "to_office_id": "SELECT p.office_id FROM hr.employee_postings p WHERE p.employee_id = %(employee_id)s"
        " AND p.effective_from <= current_date"
        " AND (p.effective_to IS NULL OR current_date < p.effective_to)",
    },
)

HANDOVERS = Kind(
    key="charge-handovers",
    table="charge_handovers",
    resource="service_events",
    label="charge handover",
    source=(
        "SELECT x.*, o.name_en AS office_name_en, p.name_en AS post_name_en,"
        " (SELECT d.short_name FROM hr.employee_postings ep"
        " JOIN hr.designations d ON d.id = ep.designation_id"
        " WHERE ep.employee_id = x.handed_over_by AND ep.effective_from <= x.handover_date"
        " AND (ep.effective_to IS NULL OR x.handover_date < ep.effective_to)) AS handed_over_by_designation,"
        " (SELECT d.short_name FROM hr.employee_postings ep"
        " JOIN hr.designations d ON d.id = ep.designation_id"
        " WHERE ep.employee_id = x.taken_over_by AND ep.effective_from <= x.handover_date"
        " AND (ep.effective_to IS NULL OR x.handover_date < ep.effective_to)) AS taken_over_by_designation,"
        " e1.employee_no AS handed_over_by_no,"
        " (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e1.id"
        " AND n.effective_from <= current_date"
        " AND (n.effective_to IS NULL OR current_date < n.effective_to)) AS handed_over_by_name_en,"
        " e2.employee_no AS taken_over_by_no,"
        " (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = e2.id"
        " AND n.effective_from <= current_date"
        " AND (n.effective_to IS NULL OR current_date < n.effective_to)) AS taken_over_by_name_en"
        " FROM hr.charge_handovers x"
        " JOIN hr.offices o ON o.id = x.office_id"
        " JOIN hr.posts p ON p.id = x.post_id"
        " JOIN hr.employees e1 ON e1.id = x.handed_over_by"
        " JOIN hr.employees e2 ON e2.id = x.taken_over_by"
    ),
    fields={
        "status": F("status", "text"),
        "office": F("office_id", "uuid"),
        "handed_over_by": F("handed_over_by", "uuid"),
        "taken_over_by": F("taken_over_by", "uuid"),
        "handover_date": F("handover_date", "date", sortable=True),
    },
    text_columns=("handed_over_by_name_en", "taken_over_by_name_en", "handed_over_by_no", "taken_over_by_no"),
    create_fields=_HO_FIELDS,
    edit_fields=frozenset(_HO_FIELDS) - {"transfer_order_id", "promotion_order_id"},
    defaults={
        "handover_date": "SELECT current_date",
        "post_id": "SELECT p.post_id FROM hr.employee_postings p WHERE p.employee_id = %(handed_over_by)s"
        " AND p.effective_from <= current_date"
        " AND (p.effective_to IS NULL OR current_date < p.effective_to)",
        "office_id": "SELECT p.office_id FROM hr.employee_postings p WHERE p.employee_id = %(handed_over_by)s"
        " AND p.effective_from <= current_date"
        " AND (p.effective_to IS NULL OR current_date < p.effective_to)",
    },
)

KINDS = {k.key: k for k in (APPOINTMENTS, TRANSFERS, PROMOTIONS, HANDOVERS)}


async def require_permission(conn: AsyncConnection[Any], resource: str, action: str) -> None:
    if not await fetch_val(conn, "SELECT hr.has_permission(%s, %s)", (resource, action)):
        raise AppError(
            403,
            "forbidden",
            f"You do not have '{action}' permission on '{resource}'.",
            {"resource": resource, "action": action},
        )


async def list_rows(conn: AsyncConnection[Any], kind: Kind, params: QueryParams) -> dict[str, Any]:
    return await run_list(conn, kind.spec, params)


async def record(conn: AsyncConnection[Any], kind: Kind, record_id: Any) -> dict[str, Any]:
    query = sql.SQL("SELECT * FROM ({}) r WHERE r.id = %s").format(sql.SQL(kind.source))
    async with conn.cursor() as cur:
        await cur.execute(query, (record_id,))
        names = [d.name for d in cur.description or []]
        row = await cur.fetchone()
    if row is None:
        raise AppError(404, "not_found", f"The {kind.label} was not found.")
    return with_version(dict(zip(names, row, strict=True)))


async def create(conn: AsyncConnection[Any], kind: Kind, values: dict[str, Any]) -> dict[str, Any]:
    values = dict(values)
    for key, expr in kind.defaults.items():
        if values.get(key) is None:
            values[key] = await fetch_val(conn, expr, {k: values.get(k) for k in kind.create_fields})
    names = [n for n in kind.create_fields if values.get(n) is not None]
    query = sql.SQL("INSERT INTO {t} ({cols}) VALUES ({vals}) RETURNING id").format(
        t=sql.Identifier("hr", kind.table),
        cols=sql.SQL(", ").join(sql.Identifier(n) for n in names),
        vals=sql.SQL(", ").join(sql.Placeholder() for _ in names),
    )
    async with conn.cursor() as cur:
        await cur.execute(query, [values[n] for n in names])
        found = await cur.fetchone()
    assert found is not None  # noqa: S101 - INSERT ... RETURNING
    return await record(conn, kind, found[0])


async def has_permission(conn: AsyncConnection[Any], resource: str, action: str) -> bool:
    return bool(await fetch_val(conn, "SELECT hr.has_permission(%s, %s)", (resource, action)))


async def find_by_order_no(conn: AsyncConnection[Any], kind: Kind, order_no: str) -> dict[str, Any]:
    """The visible record with this order no. (404 when none)."""
    query = sql.SQL("SELECT id FROM {} WHERE order_no = %s").format(sql.Identifier("hr", kind.table))
    async with conn.cursor() as cur:
        await cur.execute(query, (order_no.strip(),))
        row = await cur.fetchone()
    if row is None:
        raise AppError(404, "not_found", f"No {kind.label} has the order no. {order_no}.")
    return await record(conn, kind, row[0])


async def _status(conn: AsyncConnection[Any], kind: Kind, record_id: uuid.UUID) -> str:
    query = sql.SQL("SELECT status FROM {} WHERE id = %s").format(sql.Identifier("hr", kind.table))
    async with conn.cursor() as cur:
        await cur.execute(query, (record_id,))
        row = await cur.fetchone()
    if row is None:
        raise AppError(404, "not_found", f"The {kind.label} was not found.")
    return str(row[0])


async def update(
    conn: AsyncConnection[Any], kind: Kind, record_id: uuid.UUID, version: str, changes: dict[str, Any]
) -> dict[str, Any]:
    """Only a draft may be edited (409 'not_draft')."""
    status = await _status(conn, kind, record_id)
    if status != "draft":
        raise AppError(409, "not_draft", f"Only a draft {kind.label} can be edited; this one is {status}.")
    await apply_update(conn, ("hr", kind.table), record_id, version, changes, kind.edit_fields)
    return await record(conn, kind, record_id)


async def set_status(
    conn: AsyncConnection[Any],
    kind: Kind,
    record_id: uuid.UUID,
    version: str,
    status: str,
    extra: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Moves the status (the database decides whether the move is allowed)."""
    changes = {"status": status, **(extra or {})}
    await apply_update(conn, ("hr", kind.table), record_id, version, changes, set(changes))
    return await record(conn, kind, record_id)


async def join_appointment(
    conn: AsyncConnection[Any],
    record_id: uuid.UUID,
    version: str,
    joined_on: Any,
    employee: EmployeeCreate,
    service: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Creates the employee from the joining form, then joins the appointment; the
    database writes the first posting, 'employed' status and class rows."""
    await require_permission(conn, "employee_records", "create")
    appt = await fetch_one(conn, "SELECT status, office_id FROM hr.appointments WHERE id = %s", (record_id,))
    if appt is None:
        raise AppError(404, "not_found", "The appointment was not found.")
    if appt["status"] != "issued":
        raise AppError(
            409, "not_issued", f"Only an issued appointment can be joined; this one is {appt['status']}."
        )
    body = employee.model_copy(update={"appointed_office_id": appt["office_id"], "joining_date": joined_on})
    body = await employees.fill_defaults(conn, body)
    employees.check_create(await load_rules(conn, employees.RESOURCE), body)
    created = await employees.create(conn, body)
    joined = await set_status(
        conn,
        APPOINTMENTS,
        record_id,
        version,
        "joined",
        {"employee_id": created["id"], "joined_on": joined_on, **(service or {})},
    )
    return {"appointment": joined, "employee": await employees.record(conn, created["id"])}


async def cancel_handover(
    conn: AsyncConnection[Any], record_id: uuid.UUID, version: str, reason: str
) -> dict[str, Any]:
    """hr.charge_handovers has no cancel_reason column: the reason goes into remarks."""
    row = await fetch_one(conn, "SELECT remarks FROM hr.charge_handovers WHERE id = %s", (record_id,))
    if row is None:
        raise AppError(404, "not_found", "The charge handover was not found.")
    remarks = f"{row['remarks']}\nCancelled: {reason}" if row["remarks"] else f"Cancelled: {reason}"
    return await set_status(conn, HANDOVERS, record_id, version, "cancelled", {"remarks": remarks})
