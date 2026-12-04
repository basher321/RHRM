// Personal records (service book, nominees) and career (transfer requests, stay / cancel,
// promotion, vacancies, information sheet, ACR, rater replacement). Fields, labels, order and
// list columns are those of the design file (HRMS_TECHNICAL.html); values the design does not
// ask for are worked out by the backend.

import type { RegisterDef } from "@/components/Register";
import { act, ASK_NOTE, ASK_NOTE_REQ, ASK_REJECT, always, capText, coded, date, EMP_FIELD, never, noStatus, REG, st, text } from "./common";

const EMP_NAME = text("employee_name_en", "Employee Name", "employee_name");
const NAME_COND = { t: "Employee Name", f: "employee_name", type: "text" as const };
const DESIG_AUTO = { k: "designation_short_name", t: "Designation", auto: { from: "employee_id", path: "posting.designation_short_name" } };
const PLACE_AUTO = { k: "posting_office_name_en", t: "Place of Posting", auto: { from: "employee_id", path: "posting.office_name_en" } };
const GRADES: string[] = Array.from({ length: 20 }, (_, i) => `Grade ${i + 1}`);

export const SERVICE_BOOK: RegisterDef = {
  key: "sb.sb",
  title: "Service Book Entry",
  sub: "",
  url: REG("sb.sb"),
  resource: "service_events",
  cols: [EMP_NAME, text("office_text", "Place of Posting"), text("post_text", "Name of Post"), text("designation_text", "Designation"), date("appointment_date", "Date of Appointment"), coded("appointment_nature", "Appointment Type")],
  conds: [NAME_COND, { t: "Date of Appointment", f: "event_date", type: "date" }],
  fields: [
    EMP_FIELD,
    { k: "particulars", t: "Particulars", type: "area" },
    { k: "office_text", t: "Place of Posting" },
    { k: "post_text", t: "Name of Post" },
    { k: "designation_text", t: "Designation" },
    { k: "appointment_date", t: "Date of Appointment", type: "date" },
    { k: "appointment_nature", t: "Appointment Type", type: "select", opts: [["substantive", "Permanent"], ["officiating", "Officiating"]] },
    { k: "grade_text", t: "Grade", type: "select", opts: GRADES },
    { k: "pay_scale_text", t: "Pay Scale" },
    { k: "basic_poisha", t: "Basic Pay", type: "money" },
    { k: "suspension_days", t: "Suspension", type: "number" },
    { k: "charge_sheet_text", t: "Charge Sheet / Punishment", type: "area" },
    { k: "charge_decision_text", t: "Decision against Charge Sheet", type: "area" },
    { k: "termination_date", t: "Date of Termination / Dismissal", type: "date" },
    { k: "termination_reason", t: "Reason of Termination / Dismissal", type: "area" },
  ],
  status: noStatus,
  editable: always,
  emp: ["employee"],
};

export const NOMINEES: RegisterDef = {
  key: "nom.nom",
  title: "Nominee Register",
  sub: "",
  url: REG("nom.nom"),
  resource: "nominees",
  cols: [EMP_NAME, text("designation_short_name", "Designation"), text("scheme_name_en", "Nominee For"), text("name_en", "Name of Nominee", "nominee"), text("relation_text", "Relation to Nominee"), text("age", "Age of Nominee")],
  conds: [NAME_COND, { t: "Nominee For", f: "scheme", type: "uuid", lookup: "nominee_schemes" }, { t: "Name of Nominee", f: "nominee", type: "text" }],
  fields: [
    EMP_FIELD,
    DESIG_AUTO,
    { k: "scheme_id", t: "Nominee For", type: "lookup", lookup: "nominee_schemes", disp: "scheme_name_en", edit: false },
    { k: "name_en", t: "Name of Nominee", req: true },
    { k: "relation_text", t: "Relation to Nominee", req: true, edit: false },
    { k: "age_years", t: "Age of Nominee", type: "number", min: 0, max: 150 },
    { k: "share_bps", t: "Share of Amount (%)", type: "x100", req: true, min: 0.01, max: 100 },
    { k: "id_number", t: "NID / SSC / Birth Certificate No.", edit: false },
    { k: "photo_document_id", t: "Photo", type: "photo", upload: { employeeKey: "employee_id", title: "Nominee photo" } },
    { k: "comments", t: "Comments", type: "area" },
  ],
  editable: st("draft"),
  actions: [
    act("Submit", "submit", "edit", st("draft"), { pri: true }),
    act("Verify", "verify", "approve", st("submitted"), { pri: true }),
    act("Reject", "reject", "approve", st("submitted"), { ask: [ASK_REJECT], bad: true }),
  ],
  emp: ["employee"],
};

export const TRANSFER_REQUEST: RegisterDef = {
  key: "trf.req",
  title: "Transfer Request by Employee",
  sub: "",
  url: REG("trf.req"),
  resource: "transfers",
  cols: [EMP_NAME, text("designation_short_name", "Designation"), text("posting_office_name_en", "Place of Posting"), text("desired_office_name_en", "Desired Place of Posting")],
  conds: [NAME_COND, { t: "Desired Place of Posting", f: "desired_office", type: "uuid", lookup: "offices" }],
  fields: [
    EMP_FIELD,
    DESIG_AUTO,
    PLACE_AUTO,
    { k: "desired_office_id", t: "Desired Place of Posting", type: "lookup", lookup: "offices", disp: "desired_office_name_en", req: true },
    { k: "reason", t: "Comments", type: "area" },
  ],
  editable: st("submitted"),
  actions: [
    act("Forward", "forward", "edit", st("submitted")),
    act("Accept", "accept", "approve", st("submitted", "forwarded"), { ask: [ASK_NOTE], pri: true }),
    act("Reject", "reject", "approve", st("submitted", "forwarded"), { ask: [ASK_NOTE_REQ], bad: true }),
    act("Withdraw", "withdraw", "edit", st("submitted", "forwarded"), { bad: true }),
  ],
  emp: ["employee"],
};

export const STAY_CANCEL: RegisterDef = {
  key: "trf.cancel",
  title: "Stay / Cancel Transfer Order",
  sub: "",
  url: "/api/v1/transfer-orders",
  createUrl: "/api/v1/transfer-orders/stay-cancel",
  base: { "f.status.in": "stayed,cancelled" },
  resource: "transfers",
  cols: [
    { t: "Order No.", k: "order_no", sort: "order_no" },
    { t: "Employee Name", k: "employee_name_en", sort: "employee_name" },
    { t: "Action", k: "status", fmt: (r) => (r.status === "stayed" ? "Stay" : "Cancel") },
    { t: "Action Date", k: "action_date", kind: "date", sort: "action_date" },
  ],
  conds: [{ t: "Order No.", f: "order_no", type: "text" }, { t: "Employee Name", f: "employee_name", type: "text" }, { t: "Action Date", f: "action_date", type: "date" }],
  fields: [
    { k: "order_no", t: "Order No.", req: true },
    { k: "employee_name_en", t: "Employee Name", auto: { from: "order_no", path: "items.0.employee_name_en", url: (no) => `/api/v1/transfer-orders?f.order_no.eq=${encodeURIComponent(no)}&page_size=1` } },
    { k: "action", t: "Action", type: "select", opts: [["stay", "Stay"], ["cancel", "Cancel"]], req: true },
    { k: "action_date", t: "Action Date", type: "date" },
    { k: "cancel_reason", t: "Reason", type: "area", req: true },
  ],
  status: (r) => capText(r.status),
  editable: never,
};
// The create form sends {order_no, action, action_date, reason}.
STAY_CANCEL.fields = STAY_CANCEL.fields.map((f) => (f.k === "cancel_reason" ? { ...f, k: "reason" } : f));

export const PROMOTION_CYCLE: RegisterDef = {
  key: "promo.cycle",
  title: "December / June Promotion",
  sub: "",
  url: REG("promo.cycle"),
  resource: "promotions",
  cols: [
    EMP_NAME,
    { t: "Promotion Cycle", k: "cycle_month", fmt: (r) => (Number(r.cycle_month) === 6 ? "June" : "December") },
    text("cycle_year", "Year", "year"),
    text("from_designation_short_name", "Current Designation"),
    text("to_designation_short_name", "Proposed Designation"),
    { t: "Decision", k: "result", fmt: (r) => DECISIONS.find(([v]) => v === r.result)?.[1] ?? "" },
  ],
  conds: [NAME_COND, { t: "Year", f: "year", type: "int" }, { t: "Proposed Designation", f: "to_designation", type: "uuid", lookup: "designations" }, { t: "Decision", f: "result", type: "text", opts: [] }],
  fields: [
    EMP_FIELD,
    { k: "cycle_month", t: "Promotion Cycle", type: "select", opts: [["12", "December"], ["6", "June"]], edit: false },
    { k: "cycle_year", t: "Year", type: "number", req: true, edit: false },
    { k: "from_designation_short_name", t: "Current Designation", auto: { from: "employee_id", path: "posting.designation_short_name" } },
    { k: "to_designation_id", t: "Proposed Designation", type: "lookup", lookup: "designations", disp: "to_designation_short_name", edit: false },
    { k: "result", t: "Decision", type: "select", opts: [] },
    { k: "remarks", t: "Comments", type: "area" },
  ],
  status: noStatus,
  editable: always,
  emp: ["employee"],
};
const DECISIONS: [string, string][] = [
  ["recommended", "Recommended"],
  ["deferred", "Deferred"],
  ["not_recommended", "Rejected"],
];
PROMOTION_CYCLE.fields = PROMOTION_CYCLE.fields.map((f) => (f.k === "result" ? { ...f, opts: DECISIONS } : f));
PROMOTION_CYCLE.conds = PROMOTION_CYCLE.conds.map((c) => (c.f === "result" ? { ...c, opts: DECISIONS } : c));

export const VACANT_POSTS: RegisterDef = {
  key: "promo.vac",
  title: "Vacant Post",
  sub: "",
  url: REG("promo.vac"),
  resource: "promotions",
  base: { "f.active.eq": "true" },
  cols: [text("designation_short_name", "Designation"), text("office_name_en", "Branch / Office Name", "office_name"), date("vacant_since", "Vacant Since", "vacant_since")],
  conds: [{ t: "Designation", f: "designation", type: "uuid", lookup: "designations" }, { t: "Branch / Office Name", f: "office", type: "uuid", lookup: "offices" }, { t: "Vacant Since", f: "vacant_since", type: "date" }],
  fields: [
    { k: "designation_id", t: "Designation", type: "lookup", lookup: "designations", disp: "designation_short_name", req: true },
    { k: "office_id", t: "Branch / Office Name", type: "lookup", lookup: "offices", disp: "office_name_en", req: true },
    { k: "vacant_since", t: "Vacant Since", type: "date" },
    { k: "comments", t: "Comments", type: "area" },
  ],
  status: noStatus,
  editable: always,
  actions: [act("Delete", "deactivate", "edit", always, { bad: true })],
};

export const INFO_SHEET: RegisterDef = {
  key: "promo.info",
  title: "Information Sheet",
  sub: "",
  url: REG("promo.info"),
  resource: "promotions",
  base: { "f.active.eq": "true" },
  cols: [EMP_NAME, text("designation_short_name", "Designation"), text("posting_office_name_en", "Place of Posting"), text("highest_exam_name", "Educational Qualification"), text("home_district_name_en", "Home District"), date("date_of_birth", "Date of Birth")],
  conds: [NAME_COND],
  fields: [
    EMP_FIELD,
    DESIG_AUTO,
    PLACE_AUTO,
    { k: "highest_exam_name", t: "Educational Qualification", auto: { from: "employee_id", path: "exam_name", url: (id) => `/api/v1/employees/${id}/highest-education` } },
    { k: "home_district_name_en", t: "Home District", auto: { from: "employee_id", path: "home_district_name_en" } },
    { k: "date_of_birth", t: "Date of Birth", type: "date", auto: { from: "employee_id", path: "date_of_birth" } },
    { k: "comments", t: "Comments", type: "area" },
  ],
  status: noStatus,
  editable: always,
  actions: [act("Delete", "deactivate", "edit", always, { bad: true })],
  emp: ["employee"],
};

// Design ACR categories (spec 6 a-i) = the ACR form templates.
const ACR_CATEGORIES: [string, string][] = [
  ["officer_ho_v1", "Officer (HO)"],
  ["officer_field_zm_manager_v1", "Officer (Field - ZM/Manager)"],
  ["officer_field_other_v1", "Officer (Field - Other)"],
  ["officer_zao_v1", "Officer (ZAO)"],
  ["officer_audit_v1", "Officer (Audit)"],
  ["officer_other_v1", "Officer (Others)"],
  ["staff_ho_v1", "Staff (HO)"],
  ["staff_field_v1", "Staff (Field)"],
  ["staff_other_v1", "Staff (Others)"],
];
const ACR_STATUS: Record<string, string> = {
  requested: "Requested",
  self_submitted: "Requested",
  rated: "Rated",
  countersigned: "Rated",
  marks_checked: "Marks Checked",
  accepted: "Accepted by Employee",
  disputed: "Marks Checked",
  final: "Accepted by Employee",
  cancelled: "Cancelled",
};

export const ACR: RegisterDef = {
  key: "acr.acr",
  title: "ACR Record",
  sub: "",
  url: REG("acr.acr"),
  resource: "acr",
  cols: [
    EMP_NAME,
    { t: "ACR Category", k: "template_code", fmt: (r) => ACR_CATEGORIES.find(([c]) => c === r.template_code)?.[1] ?? String(r.template_name_en ?? "") },
    text("acr_year", "Year", "year"),
    text("rater_name_en", "Rater Name"),
    text("total_score", "Marks"),
    { t: "Status", k: "status", fmt: (r) => ACR_STATUS[String(r.status)] ?? "" },
  ],
  conds: [NAME_COND, { t: "Year", f: "year", type: "int" }],
  fields: [
    EMP_FIELD,
    { k: "template_code", t: "ACR Category", type: "select", opts: ACR_CATEGORIES, req: true, edit: false },
    { k: "acr_year", t: "Year", type: "number", req: true, edit: false },
    { k: "rater_employee_id", t: "Rater Name", type: "employee", disp: "rater_name_en", req: true, edit: false },
    { k: "total_score", t: "Marks", type: "number", show: true },
    { k: "status", t: "Status", type: "select", opts: Object.entries(ACR_STATUS), show: true },
    { k: "comments", t: "Comments", type: "area", edit: false },
  ],
  status: noStatus,
  editable: never,
  actions: [
    act("Self part submitted", "self_submit", "edit", st("requested")),
    act("Rate", "rate", "edit", st("requested", "self_submitted"), { ask: [{ k: "rater_comment", t: "Rater comment", type: "area" }], pri: true }),
    act("Countersign", "countersign", "edit", st("rated"), { ask: [{ k: "countersigner_comment", t: "Countersigner comment", type: "area" }] }),
    act("Marks checked", "marks_checked", "approve", st("rated", "countersigned")),
    act("Accepted by employee", "accept", "edit", st("marks_checked")),
    act("Dispute", "dispute", "edit", st("marks_checked"), { ask: [{ k: "employee_response_note", t: "Employee response", type: "area", req: true }] }),
    act("Finalise", "finalise", "approve", st("accepted", "disputed"), { pri: true }),
    act("Cancel", "cancel", "approve", (r) => !["final", "cancelled"].includes(String(r.status)), { bad: true }),
  ],
  emp: ["employee"],
};

export const RATER_CHANGE: RegisterDef = {
  key: "acr.rater",
  title: "Rater ID Replacement",
  sub: "",
  url: REG("acr.rater"),
  resource: "acr",
  cols: [EMP_NAME, text("old_rater_no", "Old Rater ID"), text("new_rater_no", "New Rater ID")],
  conds: [NAME_COND],
  fields: [
    EMP_FIELD,
    { k: "old_rater_no", t: "Old Rater ID", auto: { from: "employee_id", path: "items.0.rater_no", url: (id) => `${REG("acr.acr")}?f.employee.eq=${id}&sort=-year&page_size=1` } },
    { k: "new_employee_id", t: "New Rater ID", type: "employee", disp: "new_rater_no", req: true },
    { k: "reason", t: "Reason", type: "area" },
  ],
  status: noStatus,
  editable: never,
  emp: ["employee"],
};

