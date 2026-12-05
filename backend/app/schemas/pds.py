"""PDS entry (spec 47): the Personal Data Sheet values entered on the Employee Register,
and the spouse / child lists of the Employee Profile."""

from datetime import date
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, SecretStr

from app.schemas.common import Versioned

Gender = Literal["male", "female", "third_gender"]
Text = Field(default=None, max_length=300)
Short = Field(default=None, max_length=60)


class PdsDetailsIn(BaseModel):
    """Only the fields sent are written; null clears a value."""

    model_config = ConfigDict(extra="forbid")

    birth_place: str | None = Text
    passport_no: str | None = Short
    birth_certificate_no: str | None = Short
    hobby: str | None = Text
    extra_curricular: str | None = Field(default=None, max_length=1000)
    father_mobile: str | None = Field(default=None, max_length=30)
    mother_mobile: str | None = Field(default=None, max_length=30)
    office_mobile: str | None = Field(default=None, max_length=30)
    office_telephone: str | None = Field(default=None, max_length=30)
    office_email: str | None = Field(default=None, max_length=200, pattern=r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
    police_verification: Literal["yes", "no"] | None = None
    benevolent_no: str | None = Short
    employment_category: Literal["General", "ICT", "Engineering"] | None = None
    pf_type: Literal["GPF", "CPF"] | None = None
    surety_name: str | None = Text
    surety_address: str | None = Field(default=None, max_length=500)
    surety_amount_poisha: int | None = Field(default=None, ge=0)


class PdsSecretIn(BaseModel):
    """An account number; stored encrypted, never returned."""

    model_config = ConfigDict(extra="forbid")

    value: SecretStr = Field(min_length=4, max_length=34)


class SpouseIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    name_en: str = Field(min_length=1, max_length=200)
    gender: Gender | None = None
    relation: Literal["wife", "husband"] | None = None
    father_name: str | None = Field(default=None, max_length=200)
    mother_name: str | None = Field(default=None, max_length=200)
    date_of_birth: date | None = None
    nid: SecretStr | None = Field(default=None, max_length=17)
    mobile: str | None = Field(default=None, max_length=30)
    address: str | None = Field(default=None, max_length=500)
    organisation: str | None = Field(default=None, max_length=300)
    organisation_address: str | None = Field(default=None, max_length=500)
    designation_text: str | None = Field(default=None, max_length=200)


class SpousePatch(Versioned):
    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    gender: Gender | None = None
    relation: Literal["wife", "husband"] | None = None
    father_name: str | None = Field(default=None, max_length=200)
    mother_name: str | None = Field(default=None, max_length=200)
    date_of_birth: date | None = None
    nid: SecretStr | None = Field(default=None, max_length=17)
    mobile: str | None = Field(default=None, max_length=30)
    address: str | None = Field(default=None, max_length=500)
    organisation: str | None = Field(default=None, max_length=300)
    organisation_address: str | None = Field(default=None, max_length=500)
    designation_text: str | None = Field(default=None, max_length=200)


class ChildIn(BaseModel):
    model_config = ConfigDict(extra="forbid")

    name_en: str = Field(min_length=1, max_length=200)
    gender: Gender | None = None
    date_of_birth: date | None = None
    nationality: str | None = Field(default=None, max_length=60)
    country_of_residence: str | None = Field(default=None, max_length=60)
    nid: SecretStr | None = Field(default=None, max_length=17)
    birth_certificate_no: str | None = Field(default=None, max_length=60)
    is_disabled: bool | None = None
    last_qualification: str | None = Field(default=None, max_length=200)


class ChildPatch(Versioned):
    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    gender: Gender | None = None
    date_of_birth: date | None = None
    nationality: str | None = Field(default=None, max_length=60)
    country_of_residence: str | None = Field(default=None, max_length=60)
    nid: SecretStr | None = Field(default=None, max_length=17)
    birth_certificate_no: str | None = Field(default=None, max_length=60)
    is_disabled: bool | None = None
    last_qualification: str | None = Field(default=None, max_length=200)
