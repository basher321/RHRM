"""Leave (spec 36 F, G): types, accounts from the ledger, applications and their workflow,
day counts, accrual runs, encashment and the leave reports. Every balance comes from
hr.leave_ledger; every action writes ledger rows in the database."""

import uuid
from datetime import date
from typing import Any, LiteralString

from psycopg import AsyncConnection, sql

from app.crud import days_text, insert, one, rows
from app.db import fetch_val
from app.errors import AppError
from app.listing import F, ListSpec, subquery, table
from app.updating import apply_update

TYPE_FIELDS = (
    "leave_code",
    "name_en",
    "name_bn",
    "pay_rule",
    "accrual_rule",
    "accrual_divisor",
    "annual_quota_days",
    "max_balance_days",
    "max_days_per_spell",
    "max_times_in_service",
    "gender_rule",
    "is_encashable",
    "needs_certificate",
    "day_count_rule",
    "has_balance",
    "sort_order",
)
TYPE_EDIT = frozenset(TYPE_FIELDS) - {"leave_code"} | {"rules_confirmed", "is_active"}
APPLICATION_FIELDS = (
    "employee_id",
    "leave_type_id",
    "from_date",
    "to_date",
    "reason",
    "leave_address",
    "charge_given_to",
)

TYPES = ListSpec(
    source=table("hr", "leave_types"),
    fields={"code": F("leave_code", "text", sortable=True), "active": F("is_active", "bool")},
    text_columns=("leave_code", "name_en", "name_bn"),
    default_sort="code",
)

APPLICATIONS_SQL: LiteralString = (
    "SELECT v.*, a.id, a.leave_type_id, a.reason, a.leave_address, a.charge_given_to, a.decision_note,"
    " a.submitted_by, a.updated_at,"
    " (a.days_x100 / 100)::text || '.' || lpad(mod(a.days_x100, 100)::text, 2, '0') AS days_text,"
    " p.office_id"
    " FROM hr.v_leave_applications v JOIN hr.leave_applications a ON a.id = v.application_id"
    " LEFT JOIN hr.employee_postings p ON p.employee_id = a.employee_id AND p.effective_to IS NULL"
)
APPLICATIONS = ListSpec(
    source=subquery(sql.SQL(APPLICATIONS_SQL)),
    fields={
        "employee": F("employee_id", "uuid"),
        "type": F("leave_code", "text"),
        "status": F("status", "text"),
        "office": F("office_id", "uuid"),
        "from_date": F("from_date", "date", sortable=True),
        "to_date": F("to_date", "date", sortable=True),
        "employee_name": F("employee_name_en", "text", sortable=True),
    },
    text_columns=("employee_no", "employee_name_en", "leave_type_name_en"),
    default_sort="-from_date",
)
BALANCES = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT v.*, v.employee_id::text || v.leave_type_id::text AS row_key FROM hr.v_leave_balances v"
        )
    ),
    fields={
        "employee": F("employee_id", "uuid"),
        "type": F("leave_code", "text"),
        "employee_no": F("employee_no", "text", sortable=True),
        "name": F("employee_name_en", "text", sortable=True),
    },
    text_columns=("employee_no", "employee_name_en"),
    default_sort="employee_no",
    key="row_key",
)
HISTORY = ListSpec(
    source=table("hr", "v_leave_history"),
    fields={
        "employee": F("employee_id", "uuid"),
        "type": F("leave_code", "text"),
        "pay_rule": F("pay_rule", "text"),
        "from_date": F("from_date", "date", sortable=True),
        "employee_no": F("employee_no", "text", sortable=True),
    },
    text_columns=("employee_no", "employee_name_en"),
    default_sort="-from_date",
    key="application_id",
)
ENCASHMENTS = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT v.*, x.updated_at FROM hr.v_leave_encashments v"
            " JOIN hr.leave_encashments x ON x.id = v.encashment_id"
        )
    ),
    fields={
        "employee": F("employee_id", "uuid"),
        "status": F("status", "text"),
        "encash_date": F("encash_date", "date", sortable=True),
    },
    text_columns=("employee_no", "employee_name_en"),
    default_sort="-encash_date",
    key="encashment_id",
)
UNPAID = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT v.*, v.employee_id::text || v.year || '-' || v.month AS row_key"
            " FROM hr.v_monthly_unpaid_leave v"
        )
    ),
    fields={"year": F("year", "int"), "month": F("month", "int"), "employee": F("employee_id", "uuid")},
    text_columns=("employee_no",),
    default_sort="year",
    key="row_key",
)
PRIVILEGE = ListSpec(
    source=subquery(
        sql.SQL("SELECT v.*, row_number() OVER () AS row_key FROM hr.v_privilege_leave_monthly v")
    ),
    fields={"year": F("year", "int"), "employee": F("employee_id", "uuid")},
    text_columns=("employee_no",),
    default_sort="year",
    key="row_key",
)

_ACCOUNT: LiteralString = """
WITH t AS (
  SELECT lt.id, lt.leave_code, lt.name_en, lt.sort_order
    FROM hr.leave_types lt
   WHERE lt.is_active
      OR EXISTS (SELECT 1 FROM hr.leave_ledger l WHERE l.leave_type_id = lt.id AND l.employee_id = %(emp)s)
),
yr AS (SELECT make_date(extract(year FROM %(as_of)s::date)::int, 1, 1) AS y0)
SELECT t.id AS leave_type_id, t.leave_code, t.name_en AS leave_type_name_en,
       greatest(0, %(as_of)s::date - greatest(yr.y0, e.joining_date) + 1) AS period_of_duty_days,
       coalesce(sum(l.days_x100) FILTER (WHERE l.entry_side = 'credit' AND l.entry_date >= yr.y0
                                         AND l.entry_date <= %(as_of)s), 0)::int AS earned_x100,
       coalesce(sum(CASE l.entry_side WHEN 'credit' THEN l.days_x100 ELSE -l.days_x100 END)
                  FILTER (WHERE l.entry_date < yr.y0), 0)::int AS opening_x100,
       coalesce(sum(l.days_x100) FILTER (WHERE l.entry_side = 'debit' AND l.entry_kind = 'taken'
                                         AND l.entry_date >= yr.y0 AND l.entry_date <= %(as_of)s), 0)::int
         AS taken_x100,
       hr.leave_balance_x100(%(emp)s, t.id, %(as_of)s) AS balance_x100
  FROM t CROSS JOIN yr
  JOIN hr.employees e ON e.id = %(emp)s
  LEFT JOIN hr.leave_ledger l ON l.leave_type_id = t.id AND l.employee_id = %(emp)s
 GROUP BY t.id, t.leave_code, t.name_en, t.sort_order, yr.y0, e.joining_date
 ORDER BY t.sort_order, t.leave_code
"""


async def account(conn: AsyncConnection[Any], employee_id: uuid.UUID, as_of: date) -> list[dict[str, Any]]:
    """Per leave type for the calendar year of as_of: period of duty (days in service this
    year), leave earned (credits this year), leave at credit (balance carried in plus
    earned), leave taken (taken debits this year) and the balance on as_of - in days."""
    if not await fetch_val(conn, "SELECT EXISTS (SELECT 1 FROM hr.employees WHERE id = %s)", (employee_id,)):
        raise AppError(404, "not_found", "The employee was not found.")
    out = []
    for r in await rows(conn, _ACCOUNT, {"emp": employee_id, "as_of": as_of}):
        at_credit = r["opening_x100"] + r["earned_x100"]
        out.append(
            {
                "leave_type_id": r["leave_type_id"],
                "leave_code": r["leave_code"],
                "leave_type_name_en": r["leave_type_name_en"],
                "period_of_duty_days": r["period_of_duty_days"],
                "earned_days": days_text(r["earned_x100"]),
                "at_credit_days": days_text(at_credit),
                "taken_days": days_text(r["taken_x100"]),
                "balance_days": days_text(r["balance_x100"]),
                "balance_x100": r["balance_x100"],
            }
        )
    return out


async def ledger(conn: AsyncConnection[Any], employee_id: uuid.UUID, type_code: str | None) -> list[dict]:
    return await rows(
        conn,
        "SELECT l.*, t.leave_code, t.name_en AS leave_type_name_en,"
        " (l.days_x100 / 100)::text || '.' || lpad(mod(l.days_x100, 100)::text, 2, '0') AS days_text"
        " FROM hr.leave_ledger l JOIN hr.leave_types t ON t.id = l.leave_type_id"
        " WHERE l.employee_id = %s AND (%s::text IS NULL OR t.leave_code = %s)"
        " ORDER BY l.entry_date, l.created_at",
        (employee_id, type_code, type_code),
    )


async def ledger_entry(conn: AsyncConnection[Any], employee_id: uuid.UUID, kind: str, values: dict) -> dict:
    return await insert(
        conn,
        ("hr", "leave_ledger"),
        {**values, "employee_id": employee_id, "entry_kind": kind},
        ("employee_id", "leave_type_id", "entry_date", "entry_kind", "entry_side", "days_x100", "remarks"),
    )


async def application(conn: AsyncConnection[Any], application_id: Any) -> dict[str, Any]:
    return await one(conn, APPLICATIONS_SQL, "id", application_id, "leave application")


async def apply(conn: AsyncConnection[Any], values: dict[str, Any]) -> dict[str, Any]:
    row = await insert(conn, ("hr", "leave_applications"), values, APPLICATION_FIELDS)
    return await application(conn, row["id"])


async def move(
    conn: AsyncConnection[Any], application_id: uuid.UUID, version: str, status: str, extra: dict[str, Any]
) -> dict[str, Any]:
    changes = {"status": status, **{k: v for k, v in extra.items() if v is not None}}
    await apply_update(conn, ("hr", "leave_applications"), application_id, version, changes, set(changes))
    return await application(conn, application_id)


async def day_count(
    conn: AsyncConnection[Any], employee_id: Any, type_id: Any, start: date, end: date
) -> dict:
    x100 = await fetch_val(
        conn, "SELECT hr.leave_days_x100(%s, %s, %s, %s)", (employee_id, type_id, start, end)
    )
    return {"days_x100": x100, "days": days_text(x100)}


async def encashment(conn: AsyncConnection[Any], encashment_id: Any) -> dict[str, Any]:
    return await one(
        conn,
        "SELECT v.*, x.id, x.updated_at FROM hr.v_leave_encashments v"
        " JOIN hr.leave_encashments x ON x.id = v.encashment_id",
        "id",
        encashment_id,
        "encashment",
    )
