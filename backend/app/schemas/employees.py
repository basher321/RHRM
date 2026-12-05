"""Request models of the employee record API (spec 33 B, C, E, F).

Postings, status and class are not part of any model here: they change only through
service events (step 34). Identity numbers are SecretStr so they never show in a repr,
a log line or a validation error.
"""

import uuid
from datetime import date
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, SecretStr

from app.schemas.common import Versioned

Gender = Literal["male", "female", "third_gender"]
DobSource = Literal["ssc", "class_viii", "nid"]
BloodGroup = Literal["A+", "A-", "B+", "B-", "AB+", "AB-", "O+", "O-"]
MaritalStatus = Literal["single", "married", "widowed", "divorced", "separated"]
AddressKind = Literal["permanent", "mailing", "other"]


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class NameIn(_Strict):
    name_en: str = Field(min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    first_name_en: str | None = Field(default=None, max_length=100)
    middle_name_en: str | None = Field(default=None, max_length=100)
    last_name_en: str | None = Field(default=None, max_length=100)
    father_name_en: str = Field(min_length=1, max_length=200)
    father_name_bn: str | None = Field(default=None, max_length=200)
    mother_name_en: str = Field(min_length=1, max_length=200)
    mother_name_bn: str | None = Field(default=None, max_length=200)
    spouse_name_en: str | None = Field(default=None, max_length=200)
    spouse_name_bn: str | None = Field(default=None, max_length=200)
    effective_from: date | None = None  # default: date of birth


class AddressIn(_Strict):
    line_en: str = Field(min_length=1, max_length=500)
    line_bn: str | None = Field(default=None, max_length=500)
    post_office: str | None = Field(default=None, max_length=100)
    post_code: str | None = Field(default=None, pattern=r"^[0-9]{4}$")
    geo_thana_id: uuid.UUID | None = None
    thana_text: str | None = Field(default=None, max_length=100)
    # Design: one address box "(Village/Road, PO, PS, District)"; default: the home district.
    geo_district_id: uuid.UUID | None = None
    effective_from: date | None = None  # default: joining date
    village: str | None = Field(default=None, max_length=200)
    house_no: str | None = Field(default=None, max_length=100)
    road_block: str | None = Field(default=None, max_length=200)
    union_ward: str | None = Field(default=None, max_length=200)


class EmployeeCore(_Strict):
    """Core fields that may be sent at create (all) or PATCH (CORE_EDITABLE)."""

    employee_no: str | None = Field(default=None, min_length=1, max_length=40)
    file_post_code: str | None = Field(default=None, pattern=r"^[0-9]{4}$")
    date_of_birth: date | None = None
    dob_source: DobSource | None = None
    dob_as_per_nid: date | None = None
    gender: Gender | None = None
    religion_id: uuid.UUID | None = None
    blood_group: BloodGroup | None = None
    marital_status: MaritalStatus | None = None
    marriage_date: date | None = None
    home_district_id: uuid.UUID | None = None
    nationality: str | None = Field(default=None, max_length=60)
    email: str | None = Field(default=None, max_length=200)
    mobile: str | None = Field(default=None, max_length=30)
    emergency_mobile: str | None = Field(default=None, max_length=30)
    languages: list[str] | None = Field(default=None, max_length=20)
    joining_date: date | None = None
    appointed_office_id: uuid.UUID | None = None
    confirmation_date: date | None = None


class EmployeeCreate(EmployeeCore):
    """Core fields plus the first name row, the permanent and mailing addresses and
    optionally 'any other address' (GAP-11)."""

    name: NameIn
    permanent_address: AddressIn
    mailing_address: AddressIn
    other_address: AddressIn | None = None


class EmployeePatch(Versioned):
    """Only the editable core fields; the field rules are checked as well."""

    date_of_birth: date | None = None
    dob_source: DobSource | None = None
    dob_as_per_nid: date | None = None
    gender: Gender | None = None
    religion_id: uuid.UUID | None = None
    blood_group: BloodGroup | None = None
    marital_status: MaritalStatus | None = None
    marriage_date: date | None = None
    home_district_id: uuid.UUID | None = None
    nationality: str | None = Field(default=None, max_length=60)
    email: str | None = Field(default=None, max_length=200)
    mobile: str | None = Field(default=None, max_length=30)
    emergency_mobile: str | None = Field(default=None, max_length=30)
    languages: list[str] | None = Field(default=None, max_length=20)
    joining_date: date | None = None
    appointed_office_id: uuid.UUID | None = None
    confirmation_date: date | None = None


class NameChange(_Strict):
    """Fields not sent are carried over from the current name row."""

    effective_from: date
    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    first_name_en: str | None = Field(default=None, max_length=100)
    middle_name_en: str | None = Field(default=None, max_length=100)
    last_name_en: str | None = Field(default=None, max_length=100)
    father_name_en: str | None = Field(default=None, min_length=1, max_length=200)
    father_name_bn: str | None = Field(default=None, max_length=200)
    mother_name_en: str | None = Field(default=None, min_length=1, max_length=200)
    mother_name_bn: str | None = Field(default=None, max_length=200)
    spouse_name_en: str | None = Field(default=None, max_length=200)
    spouse_name_bn: str | None = Field(default=None, max_length=200)
    change_reason: str | None = Field(default=None, max_length=500)


class AddressChange(_Strict):
    """Fields not sent are carried over from the current address of that kind."""

    kind: AddressKind
    effective_from: date
    line_en: str | None = Field(default=None, min_length=1, max_length=500)
    line_bn: str | None = Field(default=None, max_length=500)
    post_office: str | None = Field(default=None, max_length=100)
    post_code: str | None = Field(default=None, pattern=r"^[0-9]{4}$")
    geo_thana_id: uuid.UUID | None = None
    thana_text: str | None = Field(default=None, max_length=100)
    geo_district_id: uuid.UUID | None = None
    village: str | None = Field(default=None, max_length=200)
    house_no: str | None = Field(default=None, max_length=100)
    road_block: str | None = Field(default=None, max_length=200)
    union_ward: str | None = Field(default=None, max_length=200)


class QuotaIn(_Strict):
    quota_type_id: uuid.UUID
    certificate_no: str | None = Field(default=None, max_length=100)


class QuotaPatch(Versioned):
    certificate_no: str | None = Field(default=None, max_length=100)


class SecretIn(_Strict):
    """An NID (10, 13 or 17 digits) or E-TIN (12 digits); checked by the database."""

    value: SecretStr = Field(min_length=1, max_length=40)


class RevealIn(_Strict):
    field: Literal["nid", "etin"]


class DocumentRef(_Strict):
    document_id: uuid.UUID
