"""Request models of the joining and release API (spec 34): appointments, transfer and
promotion orders, charge handovers. Status changes have their own small bodies."""

import uuid
from datetime import date
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.common import Versioned
from app.schemas.employees import EmployeeCreate

Text = Field(default=None, max_length=2000)


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


# Appointments --------------------------------------------------------------------------


class AppointmentIn(_Strict):
    order_no: str | None = Field(default=None, min_length=1, max_length=60)
    order_date: date
    candidate_name_en: str = Field(min_length=1, max_length=200)
    candidate_name_bn: str | None = Field(default=None, max_length=200)
    father_name_en: str | None = Field(default=None, min_length=1, max_length=200)
    address_text: str | None = Field(default=None, min_length=1, max_length=1000)
    office_id: uuid.UUID
    department_id: uuid.UUID | None = None
    # Design: entered on the Employee Register form at joining (may be given here too).
    designation_id: uuid.UUID | None = None
    post_id: uuid.UUID | None = None
    class_id: uuid.UUID | None = None
    join_by_date: date
    comments: str | None = Text


class AppointmentPatch(Versioned):
    order_date: date | None = None
    candidate_name_en: str | None = Field(default=None, min_length=1, max_length=200)
    candidate_name_bn: str | None = Field(default=None, max_length=200)
    father_name_en: str | None = Field(default=None, min_length=1, max_length=200)
    address_text: str | None = Field(default=None, min_length=1, max_length=1000)
    office_id: uuid.UUID | None = None
    department_id: uuid.UUID | None = None
    designation_id: uuid.UUID | None = None
    post_id: uuid.UUID | None = None
    class_id: uuid.UUID | None = None
    join_by_date: date | None = None
    comments: str | None = Text


class AppointmentJoin(Versioned):
    joined_on: date
    employee: EmployeeCreate
    # Design: the Employee Register form's service fields; replace the appointment's values.
    designation_id: uuid.UUID | None = None
    post_id: uuid.UUID | None = None
    class_id: uuid.UUID | None = None


# Transfer orders -----------------------------------------------------------------------


class TransferIn(_Strict):
    order_no: str | None = Field(default=None, min_length=1, max_length=60)
    order_date: date
    employee_id: uuid.UUID
    to_office_id: uuid.UUID
    to_department_id: uuid.UUID | None = None
    to_post_id: uuid.UUID | None = None  # default: the employee's present post
    to_designation_id: uuid.UUID | None = None
    reason: str | None = Text
    release_order_no: str | None = Field(default=None, max_length=60)
    comments: str | None = Text


class TransferPatch(Versioned):
    order_date: date | None = None
    to_office_id: uuid.UUID | None = None
    to_department_id: uuid.UUID | None = None
    to_post_id: uuid.UUID | None = None
    to_designation_id: uuid.UUID | None = None
    reason: str | None = Text
    release_order_no: str | None = Field(default=None, max_length=60)
    comments: str | None = Text


# Promotion orders ----------------------------------------------------------------------


class PromotionIn(_Strict):
    order_no: str | None = Field(default=None, min_length=1, max_length=60)
    order_date: date | None = None  # default: today
    employee_id: uuid.UUID
    to_designation_id: uuid.UUID
    to_post_id: uuid.UUID | None = None  # default: the employee's present post
    to_office_id: uuid.UUID | None = None  # default: the employee's present office
    to_department_id: uuid.UUID | None = None
    promotion_effective_date: date
    comments: str | None = Text


class PromotionPatch(Versioned):
    order_date: date | None = None
    to_designation_id: uuid.UUID | None = None
    to_post_id: uuid.UUID | None = None
    to_office_id: uuid.UUID | None = None
    to_department_id: uuid.UUID | None = None
    promotion_effective_date: date | None = None
    comments: str | None = Text


# Charge handovers ----------------------------------------------------------------------


class HandoverIn(_Strict):
    # Default: the handing-over employee's present office and post.
    office_id: uuid.UUID | None = None
    post_id: uuid.UUID | None = None
    handed_over_by: uuid.UUID
    taken_over_by: uuid.UUID
    handover_date: date | None = None  # default: today
    transfer_order_id: uuid.UUID | None = None
    promotion_order_id: uuid.UUID | None = None
    remarks: str | None = Text


class HandoverPatch(Versioned):
    office_id: uuid.UUID | None = None
    post_id: uuid.UUID | None = None
    handed_over_by: uuid.UUID | None = None
    taken_over_by: uuid.UUID | None = None
    handover_date: date | None = None
    remarks: str | None = Text


# Status changes ------------------------------------------------------------------------


class VersionOnly(Versioned):
    pass


class ReasonIn(Versioned):
    reason: str = Field(min_length=1, max_length=1000)


class ReleaseIn(Versioned):
    release_date: date


class JoinIn(Versioned):
    joined_on: date


class StayCancelIn(_Strict):
    """Design: Stay / Cancel Transfer Order (Order No., Action, Action Date, Reason)."""

    order_no: str = Field(min_length=1, max_length=60)
    action: Literal["stay", "cancel"]
    action_date: date | None = None  # default: today
    reason: str = Field(min_length=1, max_length=1000)
