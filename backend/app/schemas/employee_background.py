"""Request models of the background lists (spec 33 D): one create and one patch model per
kind. The database checks the rules (GPA within its scale, board for SSC / HSC, passing
year, experience before joining, ...) and its message comes back with 422."""

import uuid
from datetime import date
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field

from app.schemas.common import Versioned

DurationUnit = Literal["days", "weeks", "months", "years"]
ResultType = Literal["division", "class", "gpa", "cgpa", "grade", "pass"]


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class EducationIn(_Strict):
    exam_level_id: uuid.UUID
    exam_name: str = Field(min_length=1, max_length=200)
    group_subject: str | None = Field(default=None, max_length=200)
    institution: str = Field(min_length=1, max_length=300)
    board_id: uuid.UUID | None = None
    university_name: str | None = Field(default=None, max_length=300)
    passing_year: int = Field(ge=1900, le=2100)
    result_type: ResultType
    result_text: str | None = Field(default=None, max_length=100)
    gpa_x100: int | None = Field(default=None, ge=0, le=1000)
    gpa_scale_x100: int | None = None
    duration_years: int | None = Field(default=None, ge=1, le=20)
    session_text: str | None = Field(default=None, max_length=40)
    exam_roll: str | None = Field(default=None, max_length=40)
    certificate_document_id: uuid.UUID | None = None


class EducationPatch(Versioned):
    exam_name: str | None = Field(default=None, min_length=1, max_length=200)
    group_subject: str | None = Field(default=None, max_length=200)
    institution: str | None = Field(default=None, min_length=1, max_length=300)
    board_id: uuid.UUID | None = None
    university_name: str | None = Field(default=None, max_length=300)
    passing_year: int | None = Field(default=None, ge=1900, le=2100)
    result_type: ResultType | None = None
    result_text: str | None = Field(default=None, max_length=100)
    gpa_x100: int | None = Field(default=None, ge=0, le=1000)
    gpa_scale_x100: int | None = None
    duration_years: int | None = Field(default=None, ge=1, le=20)
    session_text: str | None = Field(default=None, max_length=40)
    exam_roll: str | None = Field(default=None, max_length=40)
    certificate_document_id: uuid.UUID | None = None


class BankingDiplomaIn(_Strict):
    exam: Literal["jaibb", "daibb", "other"]
    exam_other_name: str | None = Field(default=None, max_length=200)
    part: Literal["part_1", "part_2", "full"]
    passed_month: date
    remarks: str | None = Field(default=None, max_length=500)


class BankingDiplomaPatch(Versioned):
    passed_month: date | None = None
    remarks: str | None = Field(default=None, max_length=500)


class ProfessionalDegreeIn(_Strict):
    degree: str = Field(min_length=1, max_length=200)
    institution: str = Field(min_length=1, max_length=300)
    duration_value: int | None = Field(default=None, gt=0, le=1000)
    duration_unit: DurationUnit | None = None
    passing_year: int = Field(ge=1900, le=2100)
    remarks: str | None = Field(default=None, max_length=500)


class ProfessionalDegreePatch(Versioned):
    degree: str | None = Field(default=None, min_length=1, max_length=200)
    institution: str | None = Field(default=None, min_length=1, max_length=300)
    duration_value: int | None = Field(default=None, gt=0, le=1000)
    duration_unit: DurationUnit | None = None
    passing_year: int | None = Field(default=None, ge=1900, le=2100)
    remarks: str | None = Field(default=None, max_length=500)


class ComputerCourseIn(_Strict):
    course_title: str = Field(min_length=1, max_length=200)
    institution: str = Field(min_length=1, max_length=300)
    duration_value: int | None = Field(default=None, gt=0, le=1000)
    duration_unit: DurationUnit | None = None
    passing_date: date


class ComputerCoursePatch(Versioned):
    course_title: str | None = Field(default=None, min_length=1, max_length=200)
    institution: str | None = Field(default=None, min_length=1, max_length=300)
    duration_value: int | None = Field(default=None, gt=0, le=1000)
    duration_unit: DurationUnit | None = None
    passing_date: date | None = None


class PriorExperienceIn(_Strict):
    organisation: str = Field(min_length=1, max_length=300)
    designation_text: str | None = Field(default=None, max_length=200)
    from_date: date
    to_date: date
    is_government: bool = False
    remarks: str | None = Field(default=None, max_length=500)


class PriorExperiencePatch(Versioned):
    organisation: str | None = Field(default=None, min_length=1, max_length=300)
    designation_text: str | None = Field(default=None, max_length=200)
    from_date: date | None = None
    to_date: date | None = None
    is_government: bool | None = None
    remarks: str | None = Field(default=None, max_length=500)


class SiblingIn(_Strict):
    name_en: str = Field(min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    relation: Literal["brother", "sister"]
    date_of_birth: date | None = None
    occupation: str | None = Field(default=None, max_length=200)
    address: str | None = Field(default=None, max_length=500)
    mobile: str | None = Field(default=None, max_length=30)
    rakub_employee_id: uuid.UUID | None = None


class SiblingPatch(Versioned):
    name_en: str | None = Field(default=None, min_length=1, max_length=200)
    name_bn: str | None = Field(default=None, max_length=200)
    relation: Literal["brother", "sister"] | None = None
    date_of_birth: date | None = None
    occupation: str | None = Field(default=None, max_length=200)
    address: str | None = Field(default=None, max_length=500)
    mobile: str | None = Field(default=None, max_length=30)
    rakub_employee_id: uuid.UUID | None = None
