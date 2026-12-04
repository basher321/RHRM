"""Request models of the Company Profile API (specs/911_gap_11.md B)."""

from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.common import Versioned

SLOTS = (
    "Prepared by",
    "Checked by",
    "Verified by HRD",
    "Dealing officer",
    "Head of HRD",
    "Approved by",
    "Authorized signatory",
    "Issued by",
    "Countersigned by",
)
SEAL_CATEGORIES = ("Order", "Letter", "Certificate", "Form", "Statement", "Notice", "Report", "Payslip")
Slot = Literal[
    "Prepared by",
    "Checked by",
    "Verified by HRD",
    "Dealing officer",
    "Head of HRD",
    "Approved by",
    "Authorized signatory",
    "Issued by",
    "Countersigned by",
]
SealCategory = Literal["Order", "Letter", "Certificate", "Form", "Statement", "Notice", "Report", "Payslip"]

Short = Field(default=None, max_length=300)


class ProfilePatch(Versioned):
    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    short_name: str | None = Field(default=None, min_length=1, max_length=40)
    description_line: str | None = Short
    dept_line: str | None = Short
    address: str | None = Short
    phone: str | None = Field(default=None, max_length=60)
    email: str | None = Field(default=None, max_length=200)
    website: str | None = Field(default=None, max_length=200)
    signin_headline: str | None = Short
    signin_intro: str | None = Field(default=None, max_length=1000)
    signin_slogan: str | None = Short
    watermark: bool | None = None


class SignaturePatch(Versioned):
    position_en: str | None = Field(default=None, min_length=1, max_length=120)
    person_name: str | None = Field(default=None, max_length=120)
    slots: list[Slot] | None = Field(default=None, min_length=1)
    sort_order: int | None = Field(default=None, ge=0, le=10000)


class SealPatch(Versioned):
    name_en: str | None = Field(default=None, min_length=1, max_length=120)
    categories: list[SealCategory] | None = Field(default=None, min_length=1)
    sort_order: int | None = Field(default=None, ge=0, le=10000)


class Deactivate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    version: str = Field(min_length=1, max_length=64)
