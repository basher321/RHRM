# ruff: noqa: S608 - every SQL text here is built only from constants in this file;
# request values are always bound parameters.
"""Salary statement, lunch subsidy, T.A. bills, bonuses and income tax (spec 40).

Lists and workflows use the register engine; reports read the step 22 views; every figure
(DA, line totals, advance recovery, bonus, tax) comes from the database. Full account
numbers come only from hr.salary_statement_with_accounts (approvers) and are never logged.
"""

from collections.abc import Mapping
from datetime import date
from typing import Any, LiteralString

from psycopg import AsyncConnection, sql

from app.crud import insert, rows
from app.db import fetch_all, fetch_one, fetch_val, long_statement
from app.errors import AppError
from app.listing import F, ListSpec, run_list, subquery
from app.services import payroll
from app.services import registers as eng
from app.services.register_defs import EMP, EMP_FIELDS, EMP_TEXT, JOIN_EMP
from app.services.registers import Action, Register
from app.updating import apply_update, with_version

SAL = "salary_allowances"
TAX = "income_tax"


def _plain(row: dict[str, Any]) -> dict[str, Any]:
    return dict(row)


def report(
    view: LiteralString, fields: Mapping[str, F], text: tuple[str, ...], sort: str, key: str
) -> ListSpec:
    return ListSpec(
        source=subquery(sql.SQL("SELECT * FROM hr." + view)),
        fields=fields,
        text_columns=text,
        default_sort=sort,
        key=key,
        row_out=_plain,
    )


def where(**conds: Any) -> tuple[sql.Composable, list[Any]] | None:
    """A fixed AND condition from (column=value) pairs whose value is not None."""
    parts = [(k, v) for k, v in conds.items() if v is not None]
    if not parts:
        return None
    return (
        sql.SQL(" AND ").join(sql.SQL("{} = %s").format(sql.Identifier(k)) for k, _ in parts),
        [v for _, v in parts],
    )


# --- A. Salary statement and lunch subsidy ---------------------------------------------------

EMP_REPORT_FIELDS = {
    "employee": F("employee_id", "uuid"),
    "employee_no": F("employee_no", "text", sortable=True),
    "name": F("name_en", "text", sortable=True),
    "office": F("office_id", "uuid"),
    "sl": F("sl_no", "int", sortable=True),
}
SALARY_STATEMENT = report(
    "v_salary_statement",
    {**EMP_REPORT_FIELDS, "held": F("held", "bool"), "net": F("net_poisha", "money", sortable=True)},
    ("employee_no", "name_en", "office_name", "designation"),
    "sl",
    "employee_id",
)
LUNCH_SUBSIDY = report(
    "v_lunch_subsidy",
    {**EMP_REPORT_FIELDS, "amount": F("amount_poisha", "money", sortable=True)},
    ("employee_no", "name_en", "office_name", "designation"),
    "sl",
    "employee_id",
)


async def salary_statement(conn: AsyncConnection[Any], run_id: Any, params: Any) -> dict[str, Any]:
    await eng.require(conn, SAL, "view")
    return await run_list(conn, SALARY_STATEMENT, params, where(run_id=run_id))


async def lunch_subsidy(conn: AsyncConnection[Any], run_id: Any, params: Any) -> dict[str, Any]:
    await eng.require(conn, SAL, "view")
    return await run_list(conn, LUNCH_SUBSIDY, params, where(run_id=run_id))


async def full_accounts(conn: AsyncConnection[Any], run_id: Any) -> list[dict[str, Any]]:
    """Approvers only (the database checks approve on payroll_runs and writes a reveal row)."""
    return await fetch_all(conn, "SELECT * FROM hr.salary_statement_with_accounts(%s)", (run_id,))


# --- B. T.A. bills -------------------------------------------------------------------------

DA_RATES = Register(
    resource=SAL,
    table="ta_da_rates",
    source="SELECT t.* FROM hr.ta_da_rates t",
    fields={
        "grade_from": F("grade_from", "int", sortable=True),
        "effective_from": F("effective_from", "date", sortable=True),
    },
    text=(),
    sort="grade_from",
    create=("grade_from", "grade_to", "da_per_day_poisha", "effective_from", "effective_to"),
    edit=("effective_to",),
    required=("grade_from", "grade_to", "da_per_day_poisha", "effective_from"),
)

_BILL_SOURCE: LiteralString = (
    "SELECT t.*, " + EMP + ", o.name_en AS office_name_en,"
    " (SELECT count(*) FROM hr.ta_bill_lines l WHERE l.bill_id = t.id) AS lines"
    " FROM hr.ta_bills t JOIN hr.offices o ON o.id = t.office_id" + JOIN_EMP
)
TA_BILLS = Register(
    resource=SAL,
    table="ta_bills",
    source=_BILL_SOURCE,
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "office": F("office_id", "uuid"),
        "bill_no": F("bill_no", "text", sortable=True),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=(*EMP_TEXT, "bill_no", "purpose"),
    sort="-created",
    create=("employee_id", "purpose", "training_nomination_id", "comments"),
    edit=("purpose", "training_nomination_id", "comments"),
    required=("employee_id", "purpose"),
    actions={
        "submit": Action(perm="view", set={"status": "submitted"}),
        "check": Action(perm="edit", set={"status": "checked"}, ask=("comments",)),
        "approve": Action(
            perm="approve", set={"status": "approved"}, ask=("amount_approved_poisha", "comments")
        ),
        "reject": Action(
            perm="view", set={"status": "rejected"}, ask=("reject_reason",), required=("reject_reason",)
        ),
        "withdraw": Action(perm="view", set={"status": "withdrawn"}),
    },
)
LINE_FIELDS = (
    "journey_date",
    "from_place",
    "to_place",
    "travel_mode",
    "fare_poisha",
    "da_days_x100",
    "other_poisha",
    "remarks",
)
TA_LINES = Register(
    resource=SAL,
    table="ta_bill_lines",
    source="SELECT t.* FROM hr.ta_bill_lines t",
    fields={"bill": F("bill_id", "uuid"), "journey_date": F("journey_date", "date", sortable=True)},
    text=("from_place", "to_place"),
    sort="journey_date",
    create=("bill_id", *LINE_FIELDS),
    edit=LINE_FIELDS,
    required=("bill_id", "journey_date", "from_place", "to_place", "travel_mode"),
)
TRAVELLING_BILLS = report(
    "v_travelling_bill_report",
    {
        "employee": F("employee_id", "uuid"),
        "employee_no": F("employee_no", "text", sortable=True),
        "status": F("status", "text"),
        "office": F("office_id", "uuid"),
        "first_journey": F("first_journey_date", "date", sortable=True),
        "last_journey": F("last_journey_date", "date", sortable=True),
        "bill_no": F("bill_no", "text", sortable=True),
    },
    ("employee_no", "name_en", "bill_no", "purpose"),
    "-first_journey",
    "bill_id",
)

BILL_ACTIONS = {
    "draft": ["submit", "withdraw"],
    "submitted": ["check", "reject", "withdraw"],
    "checked": ["approve", "reject"],
}


async def bill_detail(conn: AsyncConnection[Any], bill_id: Any) -> dict[str, Any]:
    bill = await eng.get_row(conn, TA_BILLS, bill_id)
    bill["lines"] = await rows(
        conn,
        "SELECT * FROM hr.ta_bill_lines WHERE bill_id = %s ORDER BY journey_date, created_at",
        (bill_id,),
    )
    bill["allowed_actions"] = BILL_ACTIONS.get(bill["status"], [])
    return bill


async def _add_lines(conn: AsyncConnection[Any], bill_id: Any, lines: Any) -> None:
    if lines is None:
        return
    if not isinstance(lines, list):
        raise AppError(422, "invalid_input", "lines must be a list.", {"field": "lines"})
    for line in lines:
        if not isinstance(line, Mapping):
            raise AppError(422, "invalid_input", "Each line must be an object.", {"field": "lines"})
        values = eng._scalars(line, LINE_FIELDS, ("journey_date", "from_place", "to_place", "travel_mode"))  # noqa: SLF001
        await insert(conn, ("hr", "ta_bill_lines"), {**values, "bill_id": bill_id}, (*LINE_FIELDS, "bill_id"))


async def create_bill(conn: AsyncConnection[Any], body: Mapping[str, Any]) -> dict[str, Any]:
    """HR creates a bill for an employee, with its lines in the same request."""
    data = {k: v for k, v in body.items() if k != "lines"}
    bill = await eng.create_row(conn, TA_BILLS, data)
    await _add_lines(conn, bill["id"], body.get("lines"))
    return await bill_detail(conn, bill["id"])


async def add_line(conn: AsyncConnection[Any], bill_id: Any, body: Mapping[str, Any]) -> dict[str, Any]:
    await _add_lines(conn, bill_id, [body])
    return await bill_detail(conn, bill_id)


async def update_line(conn: AsyncConnection[Any], line_id: Any, body: Mapping[str, Any]) -> dict[str, Any]:
    version = body.get("version")
    if not isinstance(version, str):
        raise AppError(422, "invalid_input", "version is required.", {"field": "version"})
    changes = eng._scalars(body, LINE_FIELDS, ())  # noqa: SLF001
    return await apply_update(conn, ("hr", "ta_bill_lines"), line_id, version, changes, set(LINE_FIELDS))


async def bill_action(
    conn: AsyncConnection[Any], bill_id: Any, name: str, body: Mapping[str, Any]
) -> dict[str, Any]:
    await eng.run_action(conn, TA_BILLS, bill_id, name, body)
    return await bill_detail(conn, bill_id)


# Self-service bills (the database allows the employee's own bill; RLS shows only it).

_ME: LiteralString = "SELECT hr.current_employee_id()"


async def _me(conn: AsyncConnection[Any]) -> Any:
    emp = await fetch_val(conn, _ME)
    if emp is None:
        raise AppError(404, "not_found", "Your user is not linked to an employee record.")
    return emp


async def _own_bill(conn: AsyncConnection[Any], bill_id: Any) -> dict[str, Any]:
    emp = await _me(conn)
    bill = await bill_detail(conn, bill_id)
    if str(bill["employee_id"]) != str(emp):
        raise AppError(404, "not_found", "The record was not found.")
    return bill


async def my_bills(conn: AsyncConnection[Any]) -> list[dict[str, Any]]:
    emp = await _me(conn)
    return await rows(
        conn,
        "SELECT * FROM (" + _BILL_SOURCE + ") b WHERE b.employee_id = %s ORDER BY b.created_at DESC",
        (emp,),
    )


async def my_create_bill(conn: AsyncConnection[Any], body: Mapping[str, Any]) -> dict[str, Any]:
    emp = await _me(conn)
    values = eng._scalars(
        {k: v for k, v in body.items() if k != "lines"},
        (
            "purpose",
            "training_nomination_id",  # noqa: SLF001
            "comments",
        ),
        ("purpose",),
    )
    bill = await insert(
        conn,
        ("hr", "ta_bills"),
        {**values, "employee_id": emp},
        ("purpose", "training_nomination_id", "comments", "employee_id"),
    )
    await _add_lines(conn, bill["id"], body.get("lines"))
    return await bill_detail(conn, bill["id"])


async def my_update_bill(conn: AsyncConnection[Any], bill_id: Any, body: Mapping[str, Any]) -> dict[str, Any]:
    await _own_bill(conn, bill_id)
    version = body.get("version")
    if not isinstance(version, str):
        raise AppError(422, "invalid_input", "version is required.", {"field": "version"})
    changes = eng._scalars({k: v for k, v in body.items() if k != "lines"}, TA_BILLS.edit, ())  # noqa: SLF001
    if changes:
        await apply_update(conn, ("hr", "ta_bills"), bill_id, version, changes, set(TA_BILLS.edit))
    await _add_lines(conn, bill_id, body.get("lines"))
    return await bill_detail(conn, bill_id)


async def my_bill_step(
    conn: AsyncConnection[Any], bill_id: Any, status: str, body: Mapping[str, Any]
) -> dict[str, Any]:
    await _own_bill(conn, bill_id)
    version = body.get("version")
    if not isinstance(version, str):
        raise AppError(422, "invalid_input", "version is required.", {"field": "version"})
    await apply_update(conn, ("hr", "ta_bills"), bill_id, version, {"status": status}, {"status"})
    return await bill_detail(conn, bill_id)


# --- C. Bonuses ----------------------------------------------------------------------------

BONUS_TYPES = Register(
    resource=SAL,
    table="bonus_types",
    source="SELECT t.* FROM hr.bonus_types t",
    fields={"code": F("bonus_code", "text", sortable=True), "active": F("is_active", "bool")},
    text=("bonus_code", "name_en"),
    sort="code",
    edit=(
        "name_en",
        "name_bn",
        "basic_multiple_bps",
        "min_service_months",
        "once_per_fiscal_year",
        "is_active",
    ),
)
BONUS_LIST = report(
    "v_bonus_list",
    {
        "employee": F("employee_id", "uuid"),
        "employee_no": F("employee_no", "text", sortable=True),
        "office": F("office_id", "uuid"),
        "pay_date": F("pay_date", "date", sortable=True),
        "fiscal_year": F("fiscal_year", "int"),
        "bonus": F("bonus_code", "text"),
    },
    ("employee_no", "name_en", "office_name"),
    "employee_no",
    "employee_id",
)
LFA_LIST = report(
    "v_lfa_list",
    {
        "employee": F("employee_id", "uuid"),
        "employee_no": F("employee_no", "text", sortable=True),
        "office": F("office_id", "uuid"),
        "pay_date": F("pay_date", "date", sortable=True),
        "fiscal_year": F("fiscal_year", "int"),
    },
    ("employee_no", "name_en", "office_name"),
    "employee_no",
    "employee_id",
)


async def create_bonus_run(
    conn: AsyncConnection[Any],
    payroll_id: Any,
    bonus_code: str,
    period_key: str,
    pay_date: date,
    office_scope_id: Any,
) -> dict[str, Any]:
    await eng.require(conn, payroll.PAYROLL, "create")
    run_id = await fetch_val(
        conn,
        "SELECT hr.create_bonus_run(%s, %s, %s, %s, %s)",
        (payroll_id, bonus_code, period_key, pay_date, office_scope_id),
    )
    return await payroll.get_run(conn, run_id)


async def bonus_list(
    conn: AsyncConnection[Any],
    params: Any,
    fiscal_year: int | None,
    bonus_code: str | None,
    lfa: bool = False,
) -> dict[str, Any]:
    await eng.require(conn, SAL, "view")
    if lfa:
        return await run_list(conn, LFA_LIST, params, where(fiscal_year=fiscal_year))
    return await run_list(conn, BONUS_LIST, params, where(fiscal_year=fiscal_year, bonus_code=bonus_code))


# --- D. Income tax --------------------------------------------------------------------------

TAX_YEARS = Register(
    resource=TAX,
    table="tax_years",
    source="SELECT t.* FROM hr.tax_years t",
    fields={"year": F("fiscal_year", "int", sortable=True), "status": F("status", "text")},
    text=(),
    sort="-year",
    create=("fiscal_year",),
    required=("fiscal_year",),
)
CATEGORIES = ("general", "female_senior", "disabled", "freedom_fighter", "third_gender")
RULE_FIELDS = (
    "exempt_bps",
    "exempt_cap_poisha",
    "rebate_income_bps",
    "rebate_investment_bps",
    "rebate_cap_poisha",
    "min_tax_city_corp_poisha",
    "min_tax_other_city_poisha",
    "min_tax_other_area_poisha",
)


async def slabs(conn: AsyncConnection[Any], fiscal_year: int, category: str | None) -> list[dict[str, Any]]:
    await eng.require(conn, TAX, "view")
    return await rows(
        conn,
        "SELECT * FROM hr.tax_slabs WHERE fiscal_year = %s AND (%s::text IS NULL OR taxpayer_category = %s)"
        " ORDER BY taxpayer_category, slab_order",
        (fiscal_year, category, category),
    )


async def replace_slabs(
    conn: AsyncConnection[Any], fiscal_year: int, category: str, items: list[Mapping[str, Any]]
) -> list[dict[str, Any]]:
    """The slabs sent become slabs 1..n of the category (added or updated). Slabs above n
    cannot be deleted (no DELETE for rakub_app): they get rate 0 and stay after the last
    slab, so they never apply when the last slab sent has no width (the rest of income)."""
    await eng.require(conn, TAX, "approve")
    if category not in CATEGORIES:
        raise AppError(422, "invalid_input", f"Unknown taxpayer category '{category}'.")
    for n, item in enumerate(items, start=1):
        await conn.execute(
            "INSERT INTO hr.tax_slabs (fiscal_year, taxpayer_category, slab_order,"
            " slab_width_poisha, rate_bps)"
            " VALUES (%s, %s, %s, %s, %s) ON CONFLICT (fiscal_year, taxpayer_category,"
            " slab_order) DO UPDATE SET"
            " slab_width_poisha = EXCLUDED.slab_width_poisha, rate_bps = EXCLUDED.rate_bps",
            (fiscal_year, category, n, item.get("slab_width_poisha"), item["rate_bps"]),
        )
    await conn.execute(
        "UPDATE hr.tax_slabs SET rate_bps = 0 WHERE fiscal_year = %s AND"
        " taxpayer_category = %s AND slab_order > %s"
        " AND rate_bps <> 0",
        (fiscal_year, category, len(items)),
    )
    return await slabs(conn, fiscal_year, category)


async def rules(conn: AsyncConnection[Any], fiscal_year: int) -> dict[str, Any]:
    await eng.require(conn, TAX, "view")
    row = await fetch_one(conn, "SELECT * FROM hr.tax_rules WHERE fiscal_year = %s", (fiscal_year,))
    if row is None:
        raise AppError(404, "not_found", f"No tax rules for fiscal year {fiscal_year}.")
    return with_version(row)


async def save_rules(conn: AsyncConnection[Any], fiscal_year: int, body: Mapping[str, Any]) -> dict[str, Any]:
    await eng.require(conn, TAX, "approve")
    values = eng._scalars(body, RULE_FIELDS, RULE_FIELDS)  # noqa: SLF001
    cols = sql.SQL(", ").join(sql.Identifier(c) for c in RULE_FIELDS)
    sets = sql.SQL(", ").join(sql.SQL("{c} = EXCLUDED.{c}").format(c=sql.Identifier(c)) for c in RULE_FIELDS)
    query = sql.SQL(
        "INSERT INTO hr.tax_rules (fiscal_year, {cols}) VALUES (%s, {ph}) ON"
        " CONFLICT (fiscal_year) DO UPDATE SET {sets}"
    ).format(cols=cols, ph=sql.SQL(", ").join(sql.Placeholder() for _ in RULE_FIELDS), sets=sets)
    await conn.execute(query, [fiscal_year, *(values[c] for c in RULE_FIELDS)])
    return await rules(conn, fiscal_year)


async def calculator(
    conn: AsyncConnection[Any], fiscal_year: int, category: str, income: int
) -> dict[str, Any]:
    await eng.require(conn, TAX, "view")
    tax = await fetch_val(
        conn, "SELECT hr.tax_on_income(%s::smallint, %s, %s)", (fiscal_year, category, income)
    )
    return {"fiscal_year": fiscal_year, "category": category, "income_poisha": income, "tax_poisha": tax}


PROFILE_FIELDS = ("taxpayer_category", "area", "declared_investment_poisha", "other_income_poisha")
PROFILES = ListSpec(
    source=subquery(sql.SQL("SELECT t.*, " + EMP + " FROM hr.employee_tax_profiles t" + JOIN_EMP)),
    fields={
        **EMP_FIELDS,
        "fiscal_year": F("fiscal_year", "int", sortable=True),
        "category": F("taxpayer_category", "text"),
        "area": F("area", "text"),
    },
    text_columns=EMP_TEXT,
    default_sort="employee_no",
)


async def profiles(conn: AsyncConnection[Any], params: Any, fiscal_year: int | None) -> dict[str, Any]:
    await eng.require(conn, TAX, "view")
    return await run_list(conn, PROFILES, params, where(fiscal_year=fiscal_year))


_PROFILE: LiteralString = "SELECT * FROM hr.employee_tax_profiles WHERE employee_id = %s AND fiscal_year = %s"


async def profile(
    conn: AsyncConnection[Any], employee_id: Any, fiscal_year: int, check: bool = True
) -> dict[str, Any]:
    if check:
        await eng.require(conn, TAX, "view")
    row = await fetch_one(conn, _PROFILE, (employee_id, fiscal_year))
    if row is None:
        raise AppError(404, "not_found", f"No tax profile for fiscal year {fiscal_year}.")
    return with_version(row)


async def save_profile(
    conn: AsyncConnection[Any], employee_id: Any, body: Mapping[str, Any], check: bool = True
) -> dict[str, Any]:
    if check:
        await eng.require(conn, TAX, "edit")
    fy = body.get("fiscal_year")
    if not isinstance(fy, int):
        raise AppError(422, "invalid_input", "fiscal_year is required.", {"field": "fiscal_year"})
    values = eng._scalars({k: v for k, v in body.items() if k != "fiscal_year"}, PROFILE_FIELDS, ())  # noqa: SLF001
    full = {
        "taxpayer_category": "general",
        "area": "other_area",
        "declared_investment_poisha": 0,
        "other_income_poisha": 0,
    }
    current = await fetch_one(conn, _PROFILE, (employee_id, fy))
    if current is not None:
        full.update({k: current[k] for k in PROFILE_FIELDS})
    full.update(values)
    await conn.execute(
        "INSERT INTO hr.employee_tax_profiles (employee_id, fiscal_year, taxpayer_category, area,"
        " declared_investment_poisha, other_income_poisha) VALUES (%s, %s, %s, %s, %s, %s)"
        " ON CONFLICT (employee_id, fiscal_year) DO UPDATE SET taxpayer_category ="
        " EXCLUDED.taxpayer_category,"
        " area = EXCLUDED.area, declared_investment_poisha = EXCLUDED.declared_investment_poisha,"
        " other_income_poisha = EXCLUDED.other_income_poisha",
        (employee_id, fy, *(full[k] for k in PROFILE_FIELDS)),
    )
    return await profile(conn, employee_id, fy, check=False)


_LATEST_TAXABLE: LiteralString = (
    "SELECT coalesce(sum(l.amount_poisha), 0)::bigint FROM hr.pay_run_lines l"
    " JOIN hr.pay_components pc ON pc.id = l.component_id AND pc.is_taxable AND pc.component_kind = 'earning'"
    " WHERE l.run_employee_id = ("
    "  SELECT re.id FROM hr.pay_run_employees re JOIN hr.pay_runs r ON r.id = re.run_id"
    "  JOIN hr.pay_calendars c ON c.id = r.calendar_id"
    "  WHERE re.employee_id = %s AND c.period_end = %s AND r.status IN"
    " ('calculated', 'approved', 'finalised')"
    "  ORDER BY (r.status = 'finalised') DESC, r.calculated_at DESC NULLS LAST LIMIT 1)"
)


async def preview(
    conn: AsyncConnection[Any], employee_id: Any, fiscal_year: int, period_end: date
) -> dict[str, Any]:
    """hr.compute_annual_tax with the employee's latest calculated (or finalised) taxable pay
    for that period; nothing is saved."""
    await eng.require(conn, TAX, "view")
    taxable = await fetch_val(conn, _LATEST_TAXABLE, (employee_id, period_end))
    row = await fetch_one(
        conn,
        "SELECT * FROM hr.compute_annual_tax(%s, %s::smallint, %s, %s)",
        (employee_id, fiscal_year, period_end, taxable),
    )
    assert row is not None  # noqa: S101
    out = dict(row)
    out.pop("id", None)
    out.pop("created_at", None)
    return out


BROAD_SHEET = report(
    "v_tax_broad_sheet",
    {**EMP_REPORT_FIELDS, "fiscal_year": F("fiscal_year", "int")},
    ("employee_no", "name_en"),
    "employee_no",
    "employee_id",
)
MONTHLY_HISTORY = report(
    "v_monthly_tax_history",
    {
        **EMP_REPORT_FIELDS,
        "fiscal_year": F("fiscal_year", "int"),
        "period_end": F("period_end", "date", sortable=True),
    },
    ("employee_no", "name_en", "run_no"),
    "employee_no,period_end",
    "run_id",
)
CERTIFICATES = report(
    "v_yearly_tax_certificate",
    {**EMP_REPORT_FIELDS, "fiscal_year": F("fiscal_year", "int")},
    ("employee_no", "name_en"),
    "employee_no",
    "employee_id",
)
ASSESSMENT = report(
    "v_tax_assessment",
    {**EMP_REPORT_FIELDS, "fiscal_year": F("fiscal_year", "int")},
    ("employee_no", "name_en"),
    "employee_no",
    "employee_id",
)
REPORTS = {
    "broad-sheet": BROAD_SHEET,
    "monthly-history": MONTHLY_HISTORY,
    "certificates": CERTIFICATES,
    "assessment": ASSESSMENT,
}


async def tax_report(
    conn: AsyncConnection[Any], name: str, params: Any, fiscal_year: int | None, employee_id: Any = None
) -> dict[str, Any]:
    await eng.require(conn, TAX, "view")
    return await run_list(
        conn, REPORTS[name], params, where(fiscal_year=fiscal_year, employee_id=employee_id)
    )


async def close_year(conn: AsyncConnection[Any], fiscal_year: int) -> dict[str, Any]:
    await eng.require(conn, TAX, "approve")
    await long_statement(conn)
    items = await fetch_all(conn, "SELECT * FROM hr.close_tax_year(%s::smallint)", (fiscal_year,))
    return {
        "fiscal_year": fiscal_year,
        "employees": len(items),
        "payables": sum(1 for i in items if i["payable_id"]),
        "receivables": sum(1 for i in items if i["receivable_id"]),
        "items": items,
    }


# Self-service tax.


async def my_profile(conn: AsyncConnection[Any], fiscal_year: int) -> dict[str, Any]:
    return await profile(conn, await _me(conn), fiscal_year, check=False)


async def my_save_profile(conn: AsyncConnection[Any], body: Mapping[str, Any]) -> dict[str, Any]:
    return await save_profile(conn, await _me(conn), body, check=False)


async def my_certificate(conn: AsyncConnection[Any], fiscal_year: int) -> dict[str, Any]:
    emp = await _me(conn)
    row = await fetch_one(
        conn,
        "SELECT * FROM hr.v_yearly_tax_certificate WHERE employee_id = %s AND fiscal_year = %s",
        (emp, fiscal_year),
    )
    if row is None:
        raise AppError(404, "not_found", f"No tax deducted for fiscal year {fiscal_year}.")
    return dict(row)


async def my_history(conn: AsyncConnection[Any], fiscal_year: int) -> list[dict[str, Any]]:
    emp = await _me(conn)
    return await fetch_all(
        conn,
        "SELECT * FROM hr.v_monthly_tax_history WHERE employee_id = %s AND"
        " fiscal_year = %s ORDER BY period_end",
        (emp, fiscal_year),
    )
