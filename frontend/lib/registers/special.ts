// "3+ Years at One Place" and the Manpower Statement tabs (spec 35 read-only lists).

import type { RegisterDef } from "@/components/Register";
import { date, noStatus, REG, ro, text } from "./common";

const MAN_TABS = [
  { label: "Seniority list", key: "man.sen" },
  { label: "Post wise", key: "man.post" },
  { label: "Age wise", key: "man.age" },
  { label: "Promotion / transfer statement", key: "man.pt" },
];
const tabs = (self: string) => MAN_TABS.filter((t) => t.key !== self);

export const STAY3: RegisterDef = {
  key: "trf.stay3",
  title: "Employees at one place for 3+ years",
  sub: "Computed live from the postings; the number of years is the parameter long_stay_years (Administration › Parameters).",
  url: REG("trf.stay3"),
  resource: "transfers",
  noCreate: true,
  cols: [text("employee_no", "Employee ID", "employee_no"), text("name_en", "Name", "employee_name"), text("designation", "Designation"), text("office", "Place of Posting"), date("stay_since", "Posted since", "since"), { t: "Years", k: "stay_years", kind: "num" }],
  conds: [{ t: "Name", f: "employee_name", type: "text" }, { t: "Posted since", f: "since", type: "date" }],
  fields: [ro("name_en", "Name"), ro("designation", "Designation"), ro("office", "Place of Posting"), ro("stay_since", "Posted since", "date"), ro("stay_text", "Duration")],
  status: noStatus,
};

export const MAN_SENIORITY: RegisterDef = {
  key: "man.sen",
  title: "Manpower Statement - Seniority list",
  sub: "Computed live from the employee register (employed staff only).",
  url: REG("man.sen"),
  resource: "employee_records",
  noCreate: true,
  cols: [text("seniority_rank", "SL", "rank"), text("name_en", "Name (English)", "name"), text("designation_name_en", "Designation"), text("office_name_en", "Place of Posting"), date("joining_date", "Date of Joining"), date("date_of_birth", "Date of Birth"), text("age_text", "Age")],
  conds: [{ t: "Name", f: "name", type: "text" }],
  fields: [ro("name_en", "Name"), ro("designation_name_en", "Designation"), ro("office_name_en", "Place of Posting"), ro("designation_since", "In designation since", "date")],
  status: noStatus,
  links: tabs("man.sen"),
};

export const MAN_POST: RegisterDef = {
  key: "man.post",
  title: "Manpower Statement - Post wise",
  sub: "Employed staff by post.",
  url: REG("man.post"),
  resource: "employee_records",
  noCreate: true,
  cols: [text("post_name_en", "Post", "post"), text("name_en", "Name (English)", "name"), text("designation_name_en", "Designation"), text("office_name_en", "Place of Posting"), text("age_years", "Age")],
  conds: [{ t: "Post", f: "post", type: "text" }, { t: "Name", f: "name", type: "text" }],
  fields: [ro("name_en", "Name"), ro("post_name_en", "Post"), ro("office_name_en", "Place of Posting")],
  status: noStatus,
  links: tabs("man.post"),
};

export const MAN_AGE: RegisterDef = {
  key: "man.age",
  title: "Manpower Statement - Age wise",
  sub: "Number of employed staff by age band and designation.",
  url: REG("man.age"),
  resource: "employee_records",
  noCreate: true,
  cols: [text("age_band", "Age band", "band"), text("designation", "Designation", "designation"), { t: "Employees", k: "employees", kind: "num" }],
  conds: [{ t: "Designation", f: "designation", type: "text" }],
  fields: [ro("age_band", "Age band"), ro("designation", "Designation"), ro("employees", "Employees")],
  status: noStatus,
  links: tabs("man.age"),
};

export const MAN_PT: RegisterDef = {
  key: "man.pt",
  title: "Manpower Statement - Promotion / transfer statement",
  sub: "Employees at their present place for 2 years or more, with the tenure.",
  url: REG("man.pt"),
  resource: "employee_records",
  noCreate: true,
  cols: [text("employee_no", "Employee ID"), text("name_en", "Name (English)", "name"), text("designation_name_en", "Designation"), text("office_name_en", "Place of Posting"), date("effective_from", "Posted Since", "since"), { t: "Tenure (yrs)", k: "tenure_years", kind: "num" }],
  conds: [{ t: "Name", f: "name", type: "text" }, { t: "Posted since", f: "since", type: "date" }],
  fields: [ro("name_en", "Name"), ro("office_name_en", "Place of Posting"), ro("duration_text", "Tenure")],
  status: noStatus,
  links: tabs("man.pt"),
  emp: ["employee"],
};
