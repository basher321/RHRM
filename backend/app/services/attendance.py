"""Attendance (spec 36 B-E): setup lists, device keys and pushes, CSV import, processing,
views, exemptions and corrections, over the step-13 tables and migration 028."""

import csv
import io
import uuid
from datetime import date, datetime, timedelta
from typing import Any, LiteralString

from psycopg import AsyncConnection, sql
from psycopg.types.json import Jsonb
from pydantic import ValidationError

from app.crud import insert, one, rows
from app.db import fetch_one, fetch_val
from app.errors import AppError
from app.listing import F, ListSpec, subquery, table
from app.schemas.attendance import PushRow
from app.updating import apply_update

# List specs -----------------------------------------------------------------------------

SHIFTS = ListSpec(
    source=table("hr", "shifts"),
    fields={"code": F("shift_code", "text", sortable=True), "active": F("is_active", "bool")},
    text_columns=("shift_code", "name_en"),
    default_sort="code",
)
OFFICE_SHIFTS = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT a.*, o.name_en AS office_name_en, s.shift_code, s.name_en AS shift_name_en"
            " FROM hr.office_shift_assignments a JOIN hr.offices o ON o.id = a.office_id"
            " JOIN hr.shifts s ON s.id = a.shift_id"
        )
    ),
    fields={"office": F("office_id", "uuid"), "effective_from": F("effective_from", "date", sortable=True)},
    text_columns=("office_name_en", "shift_code"),
    default_sort="-effective_from",
)
EMPLOYEE_SHIFTS = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT a.*, e.employee_no, s.shift_code, s.name_en AS shift_name_en"
            " FROM hr.employee_shift_overrides a JOIN hr.employees e ON e.id = a.employee_id"
            " JOIN hr.shifts s ON s.id = a.shift_id"
        )
    ),
    fields={
        "employee": F("employee_id", "uuid"),
        "effective_from": F("effective_from", "date", sortable=True),
    },
    text_columns=("employee_no", "shift_code"),
    default_sort="-effective_from",
)
HOLIDAYS = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT h.*, extract(year FROM h.holiday_date)::int AS year, o.name_en AS office_name_en"
            " FROM hr.holidays h LEFT JOIN hr.offices o ON o.id = h.office_id"
        )
    ),
    fields={
        "date": F("holiday_date", "date", sortable=True),
        "year": F("year", "int"),
        "office": F("office_id", "uuid"),
        "kind": F("holiday_kind", "text"),
    },
    text_columns=("name_en", "name_bn"),
    default_sort="date",
)
DEVICES = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT d.id, d.device_code, d.device_kind, d.office_id,"
            " o.name_en AS office_name_en, d.serial_no,"
            " d.ip_address, d.last_sync_at, d.is_active, d.api_key_set_at, d.created_at, d.updated_at"
            " FROM hr.attendance_devices d LEFT JOIN hr.offices o ON o.id = d.office_id"
        )
    ),
    fields={
        "code": F("device_code", "text", sortable=True),
        "kind": F("device_kind", "text"),
        "office": F("office_id", "uuid"),
        "active": F("is_active", "bool"),
    },
    text_columns=("device_code", "serial_no", "ip_address"),
    default_sort="code",
)
UNMATCHED = ListSpec(
    source=table("hr", "v_unmatched_punches"),
    fields={
        "kind": F("device_kind", "text"),
        "enrol_id": F("enrol_id", "text", sortable=True),
        "punched_at": F("punched_at", "date", sortable=True, timestamp=True),
    },
    text_columns=("enrol_id",),
    default_sort="-punched_at",
    key="id",
)
DAILY = ListSpec(
    source=subquery(
        sql.SQL("SELECT v.*, v.employee_id::text || v.att_date::text AS row_key FROM hr.v_daily_attendance v")
    ),
    fields={
        "date": F("att_date", "date", sortable=True),
        "employee": F("employee_id", "uuid"),
        "office": F("office_id", "uuid"),
        "status": F("day_status", "text"),
        "late_minutes": F("late_minutes", "int", sortable=True),
        "early_exit_minutes": F("early_exit_minutes", "int", sortable=True),
        "employee_no": F("employee_no", "text", sortable=True),
        "name": F("employee_name_en", "text", sortable=True),
    },
    text_columns=("employee_no", "employee_name_en"),
    default_sort="employee_no",
    key="row_key",
)
MONTHLY = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT v.*, v.employee_id::text || v.year || '-' || v.month AS row_key"
            " FROM hr.v_monthly_attendance v"
        )
    ),
    fields={
        "year": F("year", "int"),
        "month": F("month", "int"),
        "employee": F("employee_id", "uuid"),
        "office": F("office_id", "uuid"),
        "employee_no": F("employee_no", "text", sortable=True),
        "name": F("employee_name_en", "text", sortable=True),
        "absent": F("absent", "int", sortable=True),
        "late": F("late", "int", sortable=True),
    },
    text_columns=("employee_no", "employee_name_en"),
    default_sort="employee_no",
    key="row_key",
)
PUNCHES = ListSpec(
    source=table("hr", "v_punch_log"),
    fields={
        "employee": F("employee_id", "uuid"),
        "date": F("punch_date", "date", sortable=True),
        "kind": F("device_kind", "text"),
        "valid": F("is_valid", "bool"),
    },
    text_columns=("employee_no", "name_en"),
    default_sort="date",
    key="punch_id",
)
EXEMPTIONS = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT x.*, e.employee_no,"
            " (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = x.employee_id"
            "   AND n.effective_from <= current_date"
            "   AND (n.effective_to IS NULL OR current_date < n.effective_to)) AS employee_name_en,"
            " CASE WHEN x.approved_by IS NULL THEN 'pending' ELSE 'approved' END AS status"
            " FROM hr.attendance_exemptions x JOIN hr.employees e ON e.id = x.employee_id"
        )
    ),
    fields={
        "employee": F("employee_id", "uuid"),
        "kind": F("exemption_kind", "text"),
        "status": F("status", "text"),
        "from_date": F("from_date", "date", sortable=True),
        "to_date": F("to_date", "date", sortable=True),
        "employee_name": F("employee_name_en", "text", sortable=True),
    },
    text_columns=("employee_no", "employee_name_en", "order_no"),
    default_sort="-from_date",
)
_CORRECTIONS_SQL: LiteralString = (
    "SELECT c.*, e.employee_no,"
    " (SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = c.employee_id"
    "   AND n.effective_from <= current_date"
    "   AND (n.effective_to IS NULL OR current_date < n.effective_to)) AS employee_name_en"
    " FROM hr.attendance_corrections c JOIN hr.employees e ON e.id = c.employee_id"
)
CORRECTIONS = ListSpec(
    source=subquery(sql.SQL(_CORRECTIONS_SQL)),
    fields={
        "employee": F("employee_id", "uuid"),
        "status": F("status", "text"),
        "date": F("att_date", "date", sortable=True),
        "employee_name": F("employee_name_en", "text", sortable=True),
    },
    text_columns=("employee_no", "employee_name_en", "reason"),
    default_sort="-date",
)
DEVICE_IDS = ListSpec(
    source=table("hr", "employee_device_ids"),
    fields={"kind": F("device_kind", "text"), "valid_from": F("valid_from", "date", sortable=True)},
    text_columns=("enrol_id",),
    default_sort="-valid_from",
)

SHIFT_EDIT = frozenset(
    {
        "name_en",
        "start_time",
        "end_time",
        "late_grace_minutes",
        "early_grace_minutes",
        "is_active",
        "sort_order",
    }
)
HOLIDAY_EDIT = frozenset({"holiday_date", "name_en", "name_bn", "holiday_kind"})
DEVICE_EDIT = frozenset({"office_id", "serial_no", "ip_address", "is_active"})
EXEMPTION_FIELDS = ("employee_id", "exemption_kind", "from_date", "to_date", "order_no", "reason")
CORRECTION_FIELDS = (
    "employee_id",
    "att_date",
    "requested_in",
    "requested_out",
    "requested_status",
    "reason",
    "source",
    "overtime_minutes",
)

# Pushes -----------------------------------------------------------------


async def import_rows(
    conn: AsyncConnection[Any], source: str, file_name: str | None, data: list[dict]
) -> dict:
    import_id = await fetch_val(
        conn, "SELECT hr.import_punches(%s, %s, %s)", (source, file_name, Jsonb(data))
    )
    found = await fetch_one(conn, "SELECT * FROM hr.attendance_imports WHERE id = %s", (import_id,))
    assert found is not None  # noqa: S101
    return found


async def push(
    conn: AsyncConnection[Any], device: dict[str, Any], body_rows: list[PushRow]
) -> dict[str, Any]:
    data = [
        {
            "device_code": device["device_code"],
            "device_kind": device["device_kind"],
            "enrol_id": r.enrol_id,
            "punched_at": r.punched_at.isoformat(),
            "lat_e6": r.lat_e6,
            "lon_e6": r.lon_e6,
            "accuracy_m": r.accuracy_m,
        }
        for r in body_rows
    ]
    return await import_rows(conn, "device_push", device["device_code"], data)


# CSV import ----------------------------------------------------------------------------

_CSV_COLUMNS = ("device_code", "enrol_id", "punched_at")


async def import_csv(conn: AsyncConnection[Any], text: str, file_name: str, commit: bool) -> dict[str, Any]:
    """device_code, enrol_id, punched_at [, lat_e6, lon_e6]. A malformed row stops the
    whole file (nothing is imported). The dry run reports what each row would do."""
    reader = csv.DictReader(io.StringIO(text))
    header = [h.strip() for h in (reader.fieldnames or [])]
    if any(c not in header for c in _CSV_COLUMNS):
        raise AppError(422, "invalid_csv", "The CSV needs the columns device_code, enrol_id, punched_at.")
    devices = {
        r["device_code"]: r["device_kind"]
        for r in await rows(conn, "SELECT device_code, device_kind FROM hr.attendance_devices")
    }
    data: list[dict[str, Any]] = []
    for no, raw in enumerate(reader, start=2):
        row = {k.strip(): (v or "").strip() for k, v in raw.items() if k}
        code = row.get("device_code", "")
        if code not in devices:
            raise AppError(422, "invalid_csv", f"Line {no}: unknown device '{code}'.", {"line": no})
        try:
            at = datetime.fromisoformat(row["punched_at"])
            lat = int(row["lat_e6"]) if row.get("lat_e6") else None
            lon = int(row["lon_e6"]) if row.get("lon_e6") else None
        except (ValueError, KeyError):
            raise AppError(
                422, "invalid_csv", f"Line {no}: punched_at or a coordinate is not valid.", {"line": no}
            ) from None
        if at.tzinfo is None or not row.get("enrol_id"):
            raise AppError(
                422,
                "invalid_csv",
                f"Line {no}: enrol_id and a time with its offset are required.",
                {"line": no},
            )
        data.append(
            {
                "device_code": code,
                "device_kind": devices[code],
                "enrol_id": row["enrol_id"],
                "punched_at": at.isoformat(),
                "lat_e6": lat,
                "lon_e6": lon,
                "line": no,
            }
        )
    if not data:
        raise AppError(422, "invalid_csv", "The CSV has no rows.")
    if commit:
        return {"committed": True, "import": await import_rows(conn, "csv", file_name, data)}

    results = []
    seen: set[tuple[str, str, str]] = set()
    for d in data:
        key = (d["device_kind"], d["enrol_id"], d["punched_at"])
        exists = await fetch_val(
            conn,
            "SELECT EXISTS (SELECT 1 FROM hr.attendance_punches WHERE device_kind = %s AND enrol_id = %s"
            " AND punched_at = %s::timestamptz)",
            key,
        )
        known = await fetch_val(
            conn,
            "SELECT EXISTS (SELECT 1 FROM hr.employee_device_ids WHERE device_kind = %s AND enrol_id = %s"
            " AND valid_from <= (%s::timestamptz AT TIME ZONE 'Asia/Dhaka')::date"
            " AND (valid_to IS NULL OR (%s::timestamptz AT TIME ZONE 'Asia/Dhaka')::date <= valid_to))",
            (d["device_kind"], d["enrol_id"], d["punched_at"], d["punched_at"]),
        )
        result = "duplicate" if exists or key in seen else ("insert" if known else "unmatched")
        seen.add(key)
        results.append(
            {"line": d["line"], "enrol_id": d["enrol_id"], "punched_at": d["punched_at"], "result": result}
        )
    return {"committed": False, "rows": results}


# Processing ----------------------------------------------------------------------------


async def process(conn: AsyncConnection[Any], day: date, office_id: uuid.UUID | None) -> int:
    return int(await fetch_val(conn, "SELECT hr.process_attendance(%s, %s)", (day, office_id)) or 0)


async def process_range(
    conn: AsyncConnection[Any], start: date, end: date, office_id: uuid.UUID | None
) -> dict:
    if end < start or (end - start).days > 30:
        raise AppError(422, "invalid_input", "The range must be 1 to 31 days, from before to.")
    out = {}
    d = start
    while d <= end:
        out[d.isoformat()] = await process(conn, d, office_id)
        d += timedelta(days=1)
    return {"days": out}


async def summary(
    conn: AsyncConnection[Any], start: date, end: date, office_id: uuid.UUID | None
) -> list[dict]:
    return await rows(conn, "SELECT * FROM hr.attendance_summary(%s, %s, %s)", (start, end, office_id))


# Exemptions and corrections ----------------------------------------------------------------


async def exemption(conn: AsyncConnection[Any], exemption_id: Any) -> dict[str, Any]:
    return await one(conn, EXEMPTION_SOURCE, "id", exemption_id, "exemption")


EXEMPTION_SOURCE: LiteralString = (
    "SELECT x.*, e.employee_no,"
    " CASE WHEN x.approved_by IS NULL THEN 'pending' ELSE 'approved' END AS status"
    " FROM hr.attendance_exemptions x JOIN hr.employees e ON e.id = x.employee_id"
)


async def approve_exemption(conn: AsyncConnection[Any], exemption_id: uuid.UUID, version: str) -> dict:
    """The database trigger sets approved_by / approved_at and refuses the creator."""
    await apply_update(
        conn,
        ("hr", "attendance_exemptions"),
        exemption_id,
        version,
        {"approved_by": await fetch_val(conn, "SELECT hr.current_user_id()")},
        {"approved_by"},
    )
    return await exemption(conn, exemption_id)


async def revoke_exemption(
    conn: AsyncConnection[Any], exemption_id: uuid.UUID, version: str, ends_on: date
) -> dict:
    """Ends an exemption early: to_date becomes ends_on (the table keeps no status)."""
    await apply_update(
        conn, ("hr", "attendance_exemptions"), exemption_id, version, {"to_date": ends_on}, {"to_date"}
    )
    return await exemption(conn, exemption_id)


async def correction(conn: AsyncConnection[Any], correction_id: Any) -> dict[str, Any]:
    return await one(conn, _CORRECTIONS_SQL, "id", correction_id, "correction")


async def create_correction(conn: AsyncConnection[Any], values: dict[str, Any]) -> dict[str, Any]:
    row = await insert(conn, ("hr", "attendance_corrections"), values, CORRECTION_FIELDS)
    return await correction(conn, row["id"])


async def decide_correction(
    conn: AsyncConnection[Any], correction_id: uuid.UUID, version: str, status: str, note: str | None
) -> dict[str, Any]:
    changes: dict[str, Any] = {"status": status}
    if note is not None:
        changes["decision_note"] = note
    await apply_update(conn, ("hr", "attendance_corrections"), correction_id, version, changes, set(changes))
    return await correction(conn, correction_id)


def parse_push(raw: list[dict]) -> list[PushRow]:
    try:
        return [PushRow.model_validate(r) for r in raw]
    except ValidationError as e:
        raise AppError(422, "invalid_input", "A punch row is not valid.", e.errors()) from None


async def create(conn: AsyncConnection[Any], tbl: str, values: dict[str, Any], fields: Any) -> dict[str, Any]:
    return await insert(conn, ("hr", tbl), values, fields)


async def get(conn: AsyncConnection[Any], tbl: LiteralString, record_id: Any, label: str) -> dict[str, Any]:
    return await one(conn, tbl, "id", record_id, label)
