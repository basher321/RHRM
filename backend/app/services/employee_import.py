"""Employee import (data upload of the staff already serving): one row per employee with the
core record, names, addresses and the present posting, designation, post, class and status.

Each row goes through the same path as the Employee Register's New form (field rules,
defaults, hr.employees insert), then gets its first posting, class and status rows. The
dry run / all-or-nothing behaviour and the approval request come from app.importing and
app.approvals, as for the office import. NID / E-TIN, pay fixation, PF and leave balances
are entered afterwards on their own screens.
"""

import re
from datetime import date
from typing import Any, LiteralString

from psycopg import AsyncConnection
from pydantic import ValidationError

from app.approvals import handler
from app.db import fetch_val
from app.errors import AppError
from app.fields import load_rules
from app.importing import CsvRow, rows_from_args, run_rows
from app.schemas.common import ImportArgs
from app.schemas.employees import EmployeeCreate
from app.services import employees

EMPLOYEE_CSV_COLUMNS = (
    "employee_no",
    "name_en",
    "name_bn",
    "father_name_en",
    "mother_name_en",
    "spouse_name_en",
    "date_of_birth",
    "gender",
    "religion_code",
    "blood_group",
    "marital_status",
    "mobile",
    "email",
    "home_district_code",
    "joining_date",
    "permanent_address",
    "mailing_address",
    "office_code",
    "designation_code",
    "post_code",
    "class_code",
    "status_code",
    "posted_since",
)

_GENDER = {
    "male": "male",
    "m": "male",
    "female": "female",
    "f": "female",
    "third_gender": "third_gender",
    "third gender": "third_gender",
    "other": "third_gender",
}
_DMY = re.compile(r"^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})$")

_ID_OF: dict[str, LiteralString] = {
    "religion_code": "SELECT id FROM hr.religions WHERE lower(religion_code) = lower(%s)",
    "home_district_code": "SELECT id FROM hr.geo_districts WHERE lower(code) = lower(%s)",
    "office_code": "SELECT id FROM hr.offices WHERE lower(office_code) = lower(%s)",
    "designation_code": "SELECT id FROM hr.designations WHERE lower(desig_code) = lower(%s)",
    "post_code": "SELECT id FROM hr.posts WHERE lower(post_code) = lower(%s)",
    "class_code": "SELECT id FROM hr.employee_classes WHERE lower(class_code) = lower(%s)",
    "status_code": "SELECT id FROM hr.employment_statuses WHERE lower(status_code) = lower(%s)",
}
_REQUIRED = (
    "name_en",
    "father_name_en",
    "mother_name_en",
    "date_of_birth",
    "gender",
    "home_district_code",
    "joining_date",
    "permanent_address",
    "office_code",
    "designation_code",
    "post_code",
)


def _bad(msg: str) -> AppError:
    return AppError(422, "invalid_input", msg)


def _date(d: dict[str, str | None], key: str) -> date | None:
    """YYYY-MM-DD or DD/MM/YYYY (also with '-' or '.')."""
    v = d.get(key)
    if v is None:
        return None
    m = _DMY.match(v)
    try:
        if m:
            return date(int(m.group(3)), int(m.group(2)), int(m.group(1)))
        return date.fromisoformat(v[:10])
    except ValueError:
        raise _bad(f"{key} '{v}' is not a date (use YYYY-MM-DD or DD/MM/YYYY)") from None


async def _id(conn: AsyncConnection[Any], d: dict[str, str | None], key: str) -> Any:
    v = d.get(key)
    if v is None:
        return None
    found = await fetch_val(conn, _ID_OF[key], (v,))
    if found is None:
        raise _bad(f"{key} '{v}' not found")
    return found


async def _apply_employee_row(conn: AsyncConnection[Any], row: CsvRow) -> None:
    d = row.data
    missing = [k for k in _REQUIRED if d.get(k) is None]
    if missing:
        raise _bad(f"Required: {', '.join(missing)}")
    gender = _GENDER.get((d.get("gender") or "").lower())
    if gender is None:
        raise _bad(f"gender '{d.get('gender')}' must be male, female or third_gender")
    joining = _date(d, "joining_date")
    district = await _id(conn, d, "home_district_code")
    try:
        body = EmployeeCreate.model_validate(
            {
                "employee_no": d.get("employee_no"),
                "date_of_birth": _date(d, "date_of_birth"),
                "gender": gender,
                "religion_id": await _id(conn, d, "religion_code"),
                "blood_group": (d.get("blood_group") or "").upper() or None,
                "marital_status": (d.get("marital_status") or "").lower() or None,
                "mobile": d.get("mobile"),
                "email": d.get("email"),
                "home_district_id": district,
                "joining_date": joining,
                "appointed_office_id": await _id(conn, d, "office_code"),
                "name": {
                    "name_en": d.get("name_en"),
                    "name_bn": d.get("name_bn"),
                    "father_name_en": d.get("father_name_en"),
                    "mother_name_en": d.get("mother_name_en"),
                    "spouse_name_en": d.get("spouse_name_en"),
                },
                "permanent_address": {"line_en": d.get("permanent_address"), "geo_district_id": district},
                "mailing_address": {
                    "line_en": d.get("mailing_address") or d.get("permanent_address"),
                    "geo_district_id": district,
                },
            }
        )
    except ValidationError as exc:
        first = exc.errors()[0]
        where = ".".join(str(x) for x in first["loc"])
        raise _bad(f"{where}: {first['msg']}") from None

    body = await employees.fill_defaults(conn, body)
    employees.check_create(await load_rules(conn, employees.RESOURCE), body)
    created = await employees.create(conn, body)
    emp_id = created["id"]

    since = _date(d, "posted_since") or joining
    await conn.execute(
        "INSERT INTO hr.employee_postings (employee_id, office_id, designation_id, post_id, source,"
        " effective_from) VALUES (%s, %s, %s, %s, 'other', %s)",
        (
            emp_id,
            body.appointed_office_id,
            await _id(conn, d, "designation_code"),
            await _id(conn, d, "post_code"),
            since,
        ),
    )
    class_id = await _id(conn, {"class_code": d.get("class_code") or "permanent"}, "class_code")
    await conn.execute(
        "INSERT INTO hr.employee_class_history (employee_id, class_id, effective_from) VALUES (%s, %s, %s)",
        (emp_id, class_id, joining),
    )
    status_id = await _id(conn, {"status_code": d.get("status_code") or "employed"}, "status_code")
    await conn.execute(
        "INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from, reason)"
        " VALUES (%s, %s, %s, 'Data upload')",
        (emp_id, status_id, joining),
    )
    await conn.execute("SELECT hr.refresh_employee_current(current_date, %s)", (emp_id,))


async def import_employees(conn: AsyncConnection[Any], rows: list[CsvRow], commit: bool) -> dict[str, Any]:
    seen: dict[str, int] = {}
    refused: dict[int, str] = {}
    for row in rows:
        no = row.data.get("employee_no")
        if no is not None:
            if no in seen:
                refused[row.no] = f"employee_no '{no}' appears twice in the file (row {seen[no]})"
            else:
                seen[no] = row.no
    return await run_rows(conn, rows, _apply_employee_row, commit, "name_en", refused, rows)


@handler("employees.import", ImportArgs)
async def import_employees_approved(conn: AsyncConnection[Any], args: ImportArgs) -> dict[str, Any]:
    return await import_employees(conn, rows_from_args(args.rows), commit=True)
