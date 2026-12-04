"""Request models of the attendance and leave APIs (spec 36)."""

import uuid
from datetime import date, datetime, time
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.common import Versioned

DeviceKind = Literal["biometric", "smart_card", "computer_login", "mobile_gps"]
DayStatus = Literal[
    "present",
    "late",
    "half_day",
    "absent",
    "leave",
    "tour",
    "training",
    "official_duty",
    "holiday",
    "weekly_off",
]


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


# Device push and self-punch -------------------------------------------------------------


class PushRow(_Strict):
    enrol_id: str = Field(min_length=1, max_length=60)
    punched_at: datetime
    lat_e6: int | None = None
    lon_e6: int | None = None
    accuracy_m: int | None = None


class PushIn(_Strict):
    rows: list[PushRow] = Field(min_length=1, max_length=5000)


class SelfPunchIn(_Strict):
    kind: Literal["mobile_gps", "computer_login"]
    lat_e6: int | None = None
    lon_e6: int | None = None
    accuracy_m: int | None = None


# Setup ---------------------------------------------------------------------------------


class ShiftIn(_Strict):
    shift_code: str = Field(pattern=r"^[a-z][a-z0-9_]*$", max_length=40)
    name_en: str = Field(min_length=1, max_length=200)
    start_time: time
    end_time: time
    late_grace_minutes: int = Field(default=15, ge=0, le=240)
    early_grace_minutes: int = Field(default=0, ge=0, le=240)
    sort_order: int = 100


class ShiftPatch(Versioned):
    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    start_time: time | None = None
    end_time: time | None = None
    late_grace_minutes: int | None = Field(default=None, ge=0, le=240)
    early_grace_minutes: int | None = Field(default=None, ge=0, le=240)
    is_active: bool | None = None
    sort_order: int | None = None


class OfficeShiftIn(_Strict):
    office_id: uuid.UUID
    shift_id: uuid.UUID
    effective_from: date


class EmployeeShiftIn(_Strict):
    employee_id: uuid.UUID
    shift_id: uuid.UUID
    effective_from: date
    reason: str = Field(min_length=1, max_length=500)


class CloseIn(Versioned):
    effective_to: date


class HolidayIn(_Strict):
    holiday_date: date
    name_en: str = Field(min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    holiday_kind: Literal["public", "bank", "optional", "special"]
    office_id: uuid.UUID | None = None


class HolidayPatch(Versioned):
    holiday_date: date | None = None
    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    holiday_kind: Literal["public", "bank", "optional", "special"] | None = None


class LocationIn(_Strict):
    latitude_e6: int = Field(ge=-90_000_000, le=90_000_000)
    longitude_e6: int = Field(ge=-180_000_000, le=180_000_000)


class DeviceIn(_Strict):
    device_code: str = Field(min_length=1, max_length=60)
    device_kind: DeviceKind
    office_id: uuid.UUID | None = None
    serial_no: str | None = Field(default=None, max_length=100)
    ip_address: str | None = Field(default=None, max_length=60)


class DevicePatch(Versioned):
    office_id: uuid.UUID | None = None
    serial_no: str | None = Field(default=None, max_length=100)
    ip_address: str | None = Field(default=None, max_length=60)
    is_active: bool | None = None


class DeviceIdIn(_Strict):
    device_kind: DeviceKind
    enrol_id: str = Field(min_length=1, max_length=60)
    valid_from: date | None = None


class DeviceIdPatch(Versioned):
    valid_to: date | None = None


class LinkIn(_Strict):
    device_kind: DeviceKind
    enrol_id: str = Field(min_length=1, max_length=60)


# Processing, exemptions, corrections ----------------------------------------------------


class ProcessIn(_Strict):
    date: date
    office_id: uuid.UUID | None = None


class ProcessRangeIn(_Strict):
    from_: date = Field(alias="from")
    to: date
    office_id: uuid.UUID | None = None
    model_config = ConfigDict(extra="forbid", populate_by_name=True)


class ExemptionIn(_Strict):
    employee_id: uuid.UUID
    exemption_kind: Literal["tour", "training", "official_duty", "other"]
    from_date: date
    to_date: date
    order_no: str | None = Field(default=None, max_length=60)
    reason: str = Field(min_length=1, max_length=1000)


class RevokeIn(Versioned):
    ends_on: date


class CorrectionIn(_Strict):
    att_date: date
    requested_in: time | None = None
    requested_out: time | None = None
    requested_status: DayStatus | None = None
    # Design: Remarks are optional on a manual entry; Source and Overtime Hours are asked.
    reason: str = Field(default="Manual entry", min_length=1, max_length=1000)
    source: Literal["computer_login", "smart_card", "biometric", "mobile_gps"] | None = None
    overtime_minutes: int | None = Field(default=None, ge=0, le=1440)


class HrCorrectionIn(CorrectionIn):
    employee_id: uuid.UUID


class DecisionIn(Versioned):
    decision_note: str | None = Field(default=None, max_length=1000)


class VersionOnly(Versioned):
    pass


# Leave ---------------------------------------------------------------------------------


class LeaveTypeIn(_Strict):
    # Design: Leave Type, Days per Year, Carry Forward Limit, Encashable, Pay; the code is made
    # from the name and the accrual rule is set later in the database when needed.
    leave_code: str | None = Field(default=None, pattern=r"^[a-z][a-z0-9_]*$", max_length=40)
    name_en: str = Field(min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    pay_rule: Literal["full", "half", "none"]
    accrual_rule: Literal["per_duty_days", "per_calendar_year", "none"] = "none"
    accrual_divisor: int | None = Field(default=None, gt=0)
    annual_quota_days: int | None = Field(default=None, gt=0)
    max_balance_days: int | None = None
    max_days_per_spell: int | None = None
    max_times_in_service: int | None = None
    gender_rule: Literal["any", "female", "male"] = "any"
    is_encashable: bool = False
    needs_certificate: bool = False
    day_count_rule: Literal["calendar", "working"] = "calendar"
    has_balance: bool = False
    sort_order: int = 100


class LeaveTypePatch(Versioned):
    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    pay_rule: Literal["full", "half", "none"] | None = None
    accrual_rule: Literal["per_duty_days", "per_calendar_year", "none"] | None = None
    accrual_divisor: int | None = Field(default=None, gt=0)
    annual_quota_days: int | None = Field(default=None, gt=0)
    max_balance_days: int | None = None
    max_days_per_spell: int | None = None
    max_times_in_service: int | None = None
    gender_rule: Literal["any", "female", "male"] | None = None
    is_encashable: bool | None = None
    needs_certificate: bool | None = None
    day_count_rule: Literal["calendar", "working"] | None = None
    has_balance: bool | None = None
    rules_confirmed: bool | None = None
    is_active: bool | None = None
    sort_order: int | None = None


class LedgerEntryIn(_Strict):
    leave_type_id: uuid.UUID
    entry_side: Literal["credit", "debit"]
    days_x100: int = Field(gt=0)
    entry_date: date
    remarks: str | None = Field(default=None, max_length=1000)


class ApplicationIn(_Strict):
    leave_type_id: uuid.UUID
    from_date: date
    to_date: date
    reason: str = Field(min_length=1, max_length=1000)
    leave_address: str | None = Field(default=None, max_length=1000)
    charge_given_to: uuid.UUID | None = None


class HrApplicationIn(ApplicationIn):
    employee_id: uuid.UUID


class CurtailIn(Versioned):
    rejoined_on: date
    decision_note: str | None = Field(default=None, max_length=1000)


class DayCountIn(_Strict):
    employee_id: uuid.UUID
    leave_type_id: uuid.UUID
    from_: date = Field(alias="from")
    to: date
    model_config = ConfigDict(extra="forbid", populate_by_name=True)


class AccrualIn(_Strict):
    month: date


class CasualYearIn(_Strict):
    year: int = Field(ge=1990, le=2100)


class EncashIn(_Strict):
    encash_date: date
