"use client";

// Employee background lists on the existing /api/v1/employees/{id}/<kind> APIs (spec 33 F):
// education, banking diplomas, professional degrees, computer literacy, prior experience and
// siblings (Annex-II 1.b - 1.f). Shown as Employee Profile tabs; add / edit need employee_records.

import { Children, type ChildDef } from "../Children";
import type { ColDef, FieldDef } from "../Register";

const UNITS: [string, string][] = [
  ["days", "Days"],
  ["weeks", "Weeks"],
  ["months", "Months"],
  ["years", "Years"],
];
const t = (k: string, title: string): ColDef => ({ t: title, k });
const d = (k: string, title: string): ColDef => ({ t: title, k, kind: "date" });
const duration: ColDef = { t: "Duration", k: "duration_value", fmt: (r) => [r.duration_value, r.duration_unit].filter(Boolean).join(" ") };

function kind(id: string, url: string, title: string, cols: ColDef[], fields: FieldDef[]): ChildDef {
  return {
    key: url,
    title,
    resource: "employee_records",
    parentField: "",
    url: `/api/v1/employees/${id}/${url}`,
    patchUrl: (row) => `/api/v1/employee-${url}/${row}`,
    addPerm: "edit",
    cols,
    fields,
  };
}

export function qualificationDefs(id: string): ChildDef[] {
  return [
    kind(
      id,
      "education",
      "Educational Qualifications",
      [t("exam_name", "Name of Exam"), t("passing_year", "Passing Year"), t("institution", "Name of Institution"), t("university_name", "University / Board"), t("result_text", "Result"), t("group_subject", "Group / Major Subject"), t("session_text", "Session"), t("exam_roll", "Exam Roll")],
      [
        { k: "exam_level_id", t: "Exam level", type: "lookup", lookup: "exam_levels", req: true, edit: false },
        { k: "exam_name", t: "Name of Exam", req: true },
        { k: "group_subject", t: "Group / Major Subject" },
        { k: "institution", t: "Name of Institution", req: true },
        { k: "board_id", t: "Board", type: "lookup", lookup: "education_boards" },
        { k: "university_name", t: "University" },
        { k: "passing_year", t: "Passing Year", type: "number", req: true },
        { k: "result_type", t: "Result type", type: "select", req: true, opts: [["division", "Division"], ["class", "Class"], ["gpa", "GPA"], ["cgpa", "CGPA"], ["grade", "Grade"], ["pass", "Pass"]] },
        { k: "result_text", t: "Result" },
        { k: "gpa_x100", t: "GPA / CGPA", type: "x100" },
        { k: "duration_years", t: "Duration in Years", type: "number", min: 1, max: 20 },
        { k: "session_text", t: "Session", help: "e.g. 2008-09" },
        { k: "exam_roll", t: "Exam Roll" },
      ],
    ),
    kind(
      id,
      "banking-diplomas",
      "Banking Diploma",
      [{ t: "Name of Exam", k: "exam", fmt: (r) => String(r.exam ?? "").toUpperCase() }, { t: "Part", k: "part", fmt: (r) => String(r.part ?? "").replace("_", " ") }, d("passed_month", "Passing Month & Year"), t("remarks", "Remarks")],
      [
        { k: "exam", t: "Name of Exam", type: "select", req: true, edit: false, opts: [["jaibb", "JAIBB"], ["daibb", "DAIBB"], ["other", "Other"]] },
        { k: "exam_other_name", t: "Exam name (if other)", edit: false },
        { k: "part", t: "Part", type: "select", req: true, edit: false, opts: [["part_1", "Part 1"], ["part_2", "Part 2"], ["full", "Full"]] },
        { k: "passed_month", t: "Passing Month & Year (any day of the month)", type: "date", req: true },
        { k: "remarks", t: "Remarks", type: "area" },
      ],
    ),
    kind(
      id,
      "professional-degrees",
      "Other Professional Degree",
      [t("degree", "Name of Degree"), duration, t("institution", "Name of Institution"), t("passing_year", "Passing Year"), t("remarks", "Remarks")],
      [
        { k: "degree", t: "Name of Degree", req: true },
        { k: "institution", t: "Name of Institution", req: true },
        { k: "duration_value", t: "Duration of Degree", type: "number" },
        { k: "duration_unit", t: "Duration unit", type: "select", opts: UNITS },
        { k: "passing_year", t: "Passing Year", type: "number", req: true },
        { k: "remarks", t: "Remarks", type: "area" },
      ],
    ),
    kind(
      id,
      "computer-courses",
      "Computer Literacy",
      [t("course_title", "Course Title"), duration, d("passing_date", "Passing Date"), t("institution", "Name of Institution")],
      [
        { k: "course_title", t: "Course Title", req: true },
        { k: "duration_value", t: "Duration of Course", type: "number" },
        { k: "duration_unit", t: "Duration unit", type: "select", opts: UNITS },
        { k: "passing_date", t: "Passing Date", type: "date", req: true },
        { k: "institution", t: "Name of Institution", req: true },
      ],
    ),
  ];
}

const GENDER: [string, string][] = [
  ["male", "Male"],
  ["female", "Female"],
  ["third_gender", "Third gender"],
];
const nidCol: ColDef = { t: "National ID No.", k: "nid_last4", fmt: (r) => (r.nid_last4 ? `****${String(r.nid_last4)}` : "") };
const nidField = { k: "nid", t: "National ID No.", help: "10, 13 or 17 digits. Stored encrypted; only the last 4 digits are shown. Type a number only to add or replace it." };
const cap = (v: unknown) => String(v ?? "").replace(/_/g, " ").replace(/^w/, (c) => c.toUpperCase());

/** Spouse and children (spec 47): the Personal Data Sheet's family parts. */
export function pdsFamilyDefs(id: string): ChildDef[] {
  return [
    kind(
      id,
      "spouses",
      "Spouse Information",
      [t("name_en", "Name"), { t: "Relation", k: "relation", fmt: (r) => cap(r.relation) }, d("date_of_birth", "Date of Birth"), nidCol, t("mobile", "Contact No."), t("organisation", "Organization"), t("designation_text", "Designation / Profession")],
      [
        { k: "name_en", t: "Name", req: true },
        { k: "gender", t: "Gender", type: "select", opts: GENDER },
        { k: "relation", t: "Relation", type: "select", opts: [["wife", "Wife"], ["husband", "Husband"]] },
        { k: "father_name", t: "Father's Name" },
        { k: "mother_name", t: "Mother's Name" },
        { k: "date_of_birth", t: "Date of Birth", type: "date" },
        nidField,
        { k: "mobile", t: "Contact No." },
        { k: "address", t: "Present Address", type: "area" },
        { k: "organisation", t: "Organization" },
        { k: "organisation_address", t: "Organization Address", type: "area" },
        { k: "designation_text", t: "Designation / Profession" },
      ],
    ),
    kind(
      id,
      "children",
      "Children Information",
      [t("name_en", "Child Name"), { t: "Gender", k: "gender", fmt: (r) => cap(r.gender) }, d("date_of_birth", "Date of Birth"), nidCol, t("birth_certificate_no", "Birth Cert. No."), { t: "Disabled", k: "is_disabled", fmt: (r) => (r.is_disabled === true ? "Yes" : r.is_disabled === false ? "No" : "") }, t("last_qualification", "Last Education Qualification")],
      [
        { k: "name_en", t: "Child Name", req: true },
        { k: "gender", t: "Gender", type: "select", opts: GENDER },
        { k: "date_of_birth", t: "Date of Birth", type: "date" },
        { k: "nationality", t: "Nationality" },
        { k: "country_of_residence", t: "Country of Residence" },
        nidField,
        { k: "birth_certificate_no", t: "Birth Certificate No." },
        { k: "is_disabled", t: "Disabled", type: "bool" },
        { k: "last_qualification", t: "Last Education Qualification" },
      ],
    ),
  ];
}

export function familyDefs(id: string): ChildDef[] {
  return [
    kind(
      id,
      "prior-experience",
      "Prior Experience",
      [t("organisation", "Organization Name"), t("designation_text", "Designation"), d("from_date", "From"), d("to_date", "To"), { t: "Government", k: "is_government", fmt: (r) => (r.is_government ? "Yes" : "No") }],
      [
        { k: "organisation", t: "Organization Name", req: true },
        { k: "designation_text", t: "Designation" },
        { k: "from_date", t: "From", type: "date", req: true },
        { k: "to_date", t: "To", type: "date", req: true },
        { k: "is_government", t: "Government service", type: "bool" },
        { k: "remarks", t: "Remarks", type: "area" },
      ],
    ),
    kind(
      id,
      "siblings",
      "Siblings' Information",
      [t("name_en", "Name"), { t: "Relation", k: "relation", fmt: (r) => (r.relation === "sister" ? "Sister" : "Brother") }, t("occupation", "Occupation"), t("address", "Address"), t("mobile", "Contacts")],
      [
        { k: "name_en", t: "Name", req: true },
        { k: "name_bn", t: "Name (Bengali)" },
        { k: "relation", t: "Relation", type: "select", req: true, opts: [["brother", "Brother"], ["sister", "Sister"]] },
        { k: "date_of_birth", t: "Date of birth", type: "date" },
        { k: "occupation", t: "Occupation" },
        { k: "address", t: "Address", type: "area" },
        { k: "mobile", t: "Contacts (mobile)" },
      ],
    ),
  ];
}

export function BackgroundLists({ defs }: { defs: ChildDef[] }) {
  return (
    <>
      {defs.map((def) => (
        <Children key={def.key} def={def} parent="" />
      ))}
    </>
  );
}
