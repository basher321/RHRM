"""Attendance setup and import (spec 36 D): shifts, office and employee shift
assignments, holidays, office coordinates, devices and their keys, employee device IDs,
CSV import and unmatched punches. Resource 'attendance'."""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request, Response, UploadFile
from psycopg import sql

from app.db import fetch_one, fetch_val
from app.errors import AppError
from app.listing import run_list
from app.schemas.attendance import (
    CloseIn,
    DeviceIdIn,
    DeviceIdPatch,
    DeviceIn,
    DevicePatch,
    EmployeeShiftIn,
    HolidayIn,
    HolidayPatch,
    LinkIn,
    LocationIn,
    OfficeShiftIn,
    ShiftIn,
    ShiftPatch,
)
from app.schemas.common import changes_of
from app.security import device_auth
from app.security.deps import AuthContext, require
from app.services import attendance as svc
from app.updating import apply_update

router = APIRouter(prefix="/api/v1", tags=["attendance setup"])

View = Annotated[AuthContext, Depends(require("attendance", "view"))]
Create = Annotated[AuthContext, Depends(require("attendance", "create"))]
Edit = Annotated[AuthContext, Depends(require("attendance", "edit"))]
MAX_CSV_BYTES = 5 * 1024 * 1024


# Shifts --------------------------------------------------------------------------------


@router.get("/attendance/shifts")
async def list_shifts(request: Request, auth: View) -> dict[str, Any]:
    return await run_list(auth.conn, svc.SHIFTS, request.query_params)


@router.post("/attendance/shifts", status_code=201)
async def create_shift(body: ShiftIn, auth: Edit) -> dict[str, Any]:
    return await svc.create(auth.conn, "shifts", body.model_dump(), ShiftIn.model_fields)


@router.patch("/attendance/shifts/{shift_id}")
async def update_shift(shift_id: uuid.UUID, body: ShiftPatch, auth: Edit) -> dict[str, Any]:
    return await apply_update(
        auth.conn, ("hr", "shifts"), shift_id, body.version, changes_of(body), svc.SHIFT_EDIT
    )


@router.get("/attendance/office-shifts")
async def list_office_shifts(request: Request, auth: View) -> dict[str, Any]:
    return await run_list(auth.conn, svc.OFFICE_SHIFTS, request.query_params)


@router.post("/attendance/office-shifts", status_code=201)
async def create_office_shift(body: OfficeShiftIn, auth: Edit) -> dict[str, Any]:
    return await svc.create(
        auth.conn, "office_shift_assignments", body.model_dump(), OfficeShiftIn.model_fields
    )


@router.patch("/attendance/office-shifts/{row_id}")
async def close_office_shift(row_id: uuid.UUID, body: CloseIn, auth: Edit) -> dict[str, Any]:
    return await apply_update(
        auth.conn,
        ("hr", "office_shift_assignments"),
        row_id,
        body.version,
        changes_of(body),
        {"effective_to"},
    )


@router.get("/attendance/employee-shifts")
async def list_employee_shifts(request: Request, auth: View) -> dict[str, Any]:
    return await run_list(auth.conn, svc.EMPLOYEE_SHIFTS, request.query_params)


@router.post("/attendance/employee-shifts", status_code=201)
async def create_employee_shift(body: EmployeeShiftIn, auth: Edit) -> dict[str, Any]:
    return await svc.create(
        auth.conn, "employee_shift_overrides", body.model_dump(), EmployeeShiftIn.model_fields
    )


@router.patch("/attendance/employee-shifts/{row_id}")
async def close_employee_shift(row_id: uuid.UUID, body: CloseIn, auth: Edit) -> dict[str, Any]:
    return await apply_update(
        auth.conn,
        ("hr", "employee_shift_overrides"),
        row_id,
        body.version,
        changes_of(body),
        {"effective_to"},
    )


# Holidays and office coordinates --------------------------------------------------------


@router.get("/attendance/holidays")
async def list_holidays(request: Request, auth: View) -> dict[str, Any]:
    """Fields date, year, office, kind."""
    return await run_list(auth.conn, svc.HOLIDAYS, request.query_params)


@router.post("/attendance/holidays", status_code=201)
async def create_holiday(body: HolidayIn, auth: Edit) -> dict[str, Any]:
    return await svc.create(auth.conn, "holidays", body.model_dump(), HolidayIn.model_fields)


@router.patch("/attendance/holidays/{holiday_id}")
async def update_holiday(holiday_id: uuid.UUID, body: HolidayPatch, auth: Edit) -> dict[str, Any]:
    return await apply_update(
        auth.conn, ("hr", "holidays"), holiday_id, body.version, changes_of(body), svc.HOLIDAY_EDIT
    )


@router.put("/offices/{office_id}/location")
async def set_location(office_id: uuid.UUID, body: LocationIn, auth: Edit) -> dict[str, Any]:
    if not await fetch_val(auth.conn, "SELECT hr.can_see_office(%s)", (office_id,)):
        raise AppError(404, "not_found", "The office was not found.")
    row = await fetch_one(
        auth.conn,
        "UPDATE hr.offices SET latitude_e6 = %s, longitude_e6 = %s WHERE id = %s"
        " RETURNING id, office_code, name_en, latitude_e6, longitude_e6",
        (body.latitude_e6, body.longitude_e6, office_id),
    )
    if row is None:
        raise AppError(404, "not_found", "The office was not found.")
    return row


# Devices -------------------------------------------------------------------------------


@router.get("/attendance/devices")
async def list_devices(request: Request, auth: View) -> dict[str, Any]:
    return await run_list(auth.conn, svc.DEVICES, request.query_params)


@router.post("/attendance/devices", status_code=201)
async def create_device(body: DeviceIn, auth: Edit) -> dict[str, Any]:
    row = await svc.create(auth.conn, "attendance_devices", body.model_dump(), DeviceIn.model_fields)
    row.pop("api_key_hash", None)
    return row


@router.patch("/attendance/devices/{device_id}")
async def update_device(device_id: uuid.UUID, body: DevicePatch, auth: Edit) -> dict[str, Any]:
    row = await apply_update(
        auth.conn, ("hr", "attendance_devices"), device_id, body.version, changes_of(body), svc.DEVICE_EDIT
    )
    row.pop("api_key_hash", None)
    return row


@router.post("/attendance/devices/{device_id}/rotate-key")
async def rotate_key(device_id: uuid.UUID, auth: Edit, response: Response) -> dict[str, Any]:
    """The new key is returned once; only its SHA-256 hash is stored."""
    key = await device_auth.rotate_key(auth.conn, device_id)
    response.headers["Cache-Control"] = "no-store"
    return {"device_id": str(device_id), "api_key": key}


# Employee device IDs --------------------------------------------------------------------


@router.get("/employees/{employee_id}/device-ids")
async def list_device_ids(employee_id: uuid.UUID, request: Request, auth: View) -> dict[str, Any]:
    return await run_list(
        auth.conn, svc.DEVICE_IDS, request.query_params, (sql.SQL("employee_id = %s"), [employee_id])
    )


@router.post("/employees/{employee_id}/device-ids", status_code=201)
async def add_device_id(employee_id: uuid.UUID, body: DeviceIdIn, auth: Edit) -> dict[str, Any]:
    values = {**body.model_dump(), "employee_id": employee_id}
    return await svc.create(
        auth.conn, "employee_device_ids", values, ("employee_id", "device_kind", "enrol_id", "valid_from")
    )


@router.patch("/employee-device-ids/{row_id}")
async def update_device_id(row_id: uuid.UUID, body: DeviceIdPatch, auth: Edit) -> dict[str, Any]:
    return await apply_update(
        auth.conn, ("hr", "employee_device_ids"), row_id, body.version, changes_of(body), {"valid_to"}
    )


# CSV import and unmatched punches ---------------------------------------------------------


@router.post("/attendance/import")
async def import_csv(file: UploadFile, auth: Create, commit: bool = False) -> dict[str, Any]:
    """?commit=false (default) is a dry run listing each row's result."""
    raw = await file.read(MAX_CSV_BYTES + 1)
    if len(raw) > MAX_CSV_BYTES:
        raise AppError(413, "too_large", "The CSV is larger than 5 MB.")
    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        raise AppError(422, "invalid_csv", "The CSV must be UTF-8 text.") from None
    return await svc.import_csv(auth.conn, text, file.filename or "upload.csv", commit)


@router.get("/attendance/unmatched")
async def unmatched(request: Request, auth: View) -> dict[str, Any]:
    return await run_list(auth.conn, svc.UNMATCHED, request.query_params)


@router.post("/attendance/unmatched/link")
async def link_unmatched(body: LinkIn, auth: Edit) -> dict[str, Any]:
    linked = await fetch_val(
        auth.conn, "SELECT hr.link_unmatched_punches(%s, %s)", (body.device_kind, body.enrol_id)
    )
    return {"linked": int(linked or 0)}
