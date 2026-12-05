// Attendance and leave (spec 36 APIs), training, medical, achievement and reward (spec 35).
// Fields, labels, order and list columns are those of the design file (HRMS_TECHNICAL.html)
// and the spec's field lists (Annex-II 9-13); other values are worked out by the backend.

import type { FieldDef, RegisterDef } from "@/components/Register";
import { act, always, ASK_NOTE, ASK_NOTE_REQ, ASK_PAID, ASK_REJECT, capText, date, EMP_FIELD, money, noStatus, opts, REG, st, text } from "./common";

const EMP_NAME = text("employee_name_en", "Employee Name", "employee_name");
const NAME_COND = { t: "Employee Name", f: "employee_name", type: "text" as const };
const DESIG_AUTO: FieldDef = { k: "designation_short_name", t: "Designation", auto: { from: "employee_id", path: "posting.designation_short_name" } };
const PLACE_AUTO: FieldDef = { k: "posting_office_name_en", t: "Place of Posting", auto: { from: "employee_id", path: "posting.office_name_en" } };

// --- Attendance ----------------------------------------------------------------------------

// Design: Computer Login / Smart Card / Biometric / Mobile/GPS (spec 9 a-d).
const SOURCES: [string, string][] = [
  ["computer_login", "Computer Login"],
  ["smart_card", "Smart Card"],
  ["biometric", "Biometric"],
  ["mobile_gps", "Mobile/GPS"],
];
const sourceText = (v: unknown) =>
  String(v ?? "")
    .split(",")
    .map((x) => SOURCES.find(([c]) => c === x.trim())?.[1] ?? capText(x.trim()))
    .filter(Boolean)
    .join(", ");

export const ATTENDANCE_LOG: RegisterDef = {
  key: "att.att",
  title: "Attendance Log",
  sub: "",
  url: "/api/v1/attendance/daily",
  createUrl: "/api/v1/attendance/corrections",
  resource: "attendance",
  cols: [
    text("employee_name_en", "Employee Name", "name"),
    date("att_date", "Date", "date"),
    { t: "Source", k: "sources", fmt: (r) => sourceText(r.sources) },
    text("in_time", "Check In"),
    text("out_time", "Check Out"),
    { t: "Overtime Hours", k: "overtime_minutes", kind: "num", fmt: (r) => (r.overtime_minutes ? (Number(r.overtime_minutes) / 60).toFixed(2) : "") },
  ],
  conds: [{ t: "Employee Name", f: "name", type: "text" }, { t: "Date", f: "date", type: "date" }],
  fields: [
    { ...EMP_FIELD, edit: false },
    { k: "att_date", t: "Date", type: "date", req: true, edit: false },
    { k: "source", t: "Source", type: "select", opts: SOURCES, req: true, edit: false, disp: "sources" },
    { k: "requested_in", t: "Check In", disp: "in_time", edit: false },
    { k: "requested_out", t: "Check Out", disp: "out_time", edit: false },
    { k: "overtime_minutes", t: "Overtime Hours", type: "number", scale: 60, edit: false },
    { k: "reason", t: "Remarks", type: "area", edit: false },
  ],
  status: (r) => capText(r.day_status),
  editable: () => false,
  // Manual entries wait for approval there (spec: entries requiring authorization).
  links: [{ label: "Corrections", key: "att.corr" }],
};

export const ATTENDANCE_CORRECTIONS: RegisterDef = {
  key: "att.corr",
  title: "Attendance Corrections",
  sub: "",
  url: "/api/v1/attendance/corrections",
  resource: "attendance",
  noCreate: true,
  cols: [EMP_NAME, date("att_date", "Date", "date"), { t: "Source", k: "source", fmt: (r) => sourceText(r.source) }, text("requested_in", "Check In"), text("requested_out", "Check Out"), { t: "Overtime Hours", k: "overtime_minutes", kind: "num", fmt: (r) => (r.overtime_minutes ? (Number(r.overtime_minutes) / 60).toFixed(2) : "") }],
  conds: [NAME_COND, { t: "Date", f: "date", type: "date" }],
  fields: [
    { ...EMP_FIELD, edit: false },
    { k: "att_date", t: "Date", type: "date", edit: false },
    { k: "source", t: "Source", type: "select", opts: SOURCES, edit: false },
    { k: "requested_in", t: "Check In", edit: false },
    { k: "requested_out", t: "Check Out", edit: false },
    { k: "overtime_minutes", t: "Overtime Hours", type: "number", scale: 60, edit: false },
    { k: "reason", t: "Remarks", type: "area", edit: false },
  ],
  editable: () => false,
  links: [{ label: "Attendance Log", key: "att.att" }],
  actions: [
    act("Approve", "approve", "approve", st("submitted"), { ask: [ASK_NOTE], pri: true }),
    act("Reject", "reject", "approve", st("submitted"), { ask: [ASK_NOTE], bad: true }),
  ],
  emp: ["employee"],
};

// --- Leave -----------------------------------------------------------------------------------

export const LEAVE_ACCOUNT: RegisterDef = {
  key: "leave.acc",
  title: "Leave Account",
  sub: "",
  url: REG("leave.acc"),
  resource: "leave",
  cols: [
    EMP_NAME,
    text("leave_type_name_en", "Leave Type"),
    { t: "Period of Duty (days)", k: "period_of_duty_days", kind: "num" },
    { t: "Leave Earned (days)", k: "earned_days", kind: "num" },
    { t: "Leave at Credit (days)", k: "at_credit_days", kind: "num" },
    { t: "Leave Taken (days)", k: "taken_days", kind: "num" },
  ],
  conds: [NAME_COND, { t: "Leave Type", f: "type", type: "uuid", lookup: "leave_types" }],
  fields: [
    EMP_FIELD,
    { k: "leave_type_id", t: "Leave Type", type: "lookup", lookup: "leave_types", disp: "leave_type_name_en", req: true },
    { k: "period_of_duty_days", t: "Period of Duty (days)", type: "number", show: true },
    { k: "earned_days", t: "Leave Earned (days)", type: "number", show: true },
    { k: "at_credit_days", t: "Leave at Credit (days)", type: "number", show: true },
    { k: "taken_days", t: "Leave Taken (days)", type: "number", show: true },
    { k: "balance_x100", t: "Balance (days)", type: "x100", req: true },
    { k: "prl_days", t: "PRL Sanction (days)", type: "number", show: true },
    { k: "encashment_days", t: "Encashment (days)", type: "number", show: true },
    { k: "remarks", t: "Remarks", type: "area" },
  ],
  status: noStatus,
  editable: () => false,
  // Leave applications and their approval (self service applies; spec 13 g).
  links: [{ label: "Leave applications", key: "leave.apps" }],
  emp: ["employee"],
};

export const LEAVE_APPLICATIONS: RegisterDef = {
  key: "leave.apps",
  title: "Leave Applications",
  sub: "",
  url: "/api/v1/leave/applications",
  resource: "leave",
  cols: [EMP_NAME, text("leave_type_name_en", "Leave Type"), date("from_date", "From", "from_date"), date("to_date", "To", "to_date"), { t: "Days", k: "days_text", kind: "num" }],
  conds: [NAME_COND, { t: "From", f: "from_date", type: "date" }],
  fields: [
    { ...EMP_FIELD, edit: false },
    { k: "leave_type_id", t: "Leave Type", type: "lookup", lookup: "leave_types", disp: "leave_type_name_en", req: true, edit: false },
    { k: "from_date", t: "From", type: "date", req: true, edit: false },
    { k: "to_date", t: "To", type: "date", req: true, edit: false },
    { k: "reason", t: "Reason", type: "area", req: true, edit: false },
  ],
  editable: () => false,
  actions: [
    act("Recommend", "recommend", "edit", st("submitted"), { ask: [ASK_NOTE] }),
    act("Approve", "approve", "approve", st("submitted", "recommended"), { ask: [ASK_NOTE], pri: true }),
    act("Reject", "reject", "approve", st("submitted", "recommended"), { ask: [ASK_NOTE_REQ], bad: true }),
    act("Cancel", "cancel", "approve", st("approved"), { ask: [ASK_NOTE], bad: true }),
    act("Curtail", "curtail", "approve", st("approved"), { ask: [{ k: "rejoined_on", t: "Rejoined on", type: "date", req: true }, ASK_NOTE] }),
    act("Withdraw", "withdraw", "edit", st("submitted", "recommended"), { bad: true }),
  ],
  links: [{ label: "Leave Account", key: "leave.acc" }],
  emp: ["employee"],
};

// Design: Earned Leave / Casual Leave / ... / PRL; Pay Full / Half-average / Without pay.
const LEAVE_NAMES = ["Earned Leave", "Casual Leave", "Medical Leave", "Maternity Leave", "Study Leave", "Leave without Pay", "Half-average Pay Leave", "PRL"];

export const LEAVE_TYPES: RegisterDef = {
  key: "leave.setup",
  title: "Leave Type Setup",
  sub: "",
  url: "/api/v1/leave/types",
  resource: "leave",
  cols: [text("name_en", "Leave Type"), text("annual_quota_days", "Days per Year"), text("max_balance_days", "Carry Forward Limit (days)"), { t: "Encashable", k: "is_encashable", fmt: (r) => (r.is_encashable ? "Yes" : "No") }, { t: "Pay", k: "pay_rule", fmt: (r) => ({ full: "Full", half: "Half-average", none: "Without pay" })[String(r.pay_rule)] ?? "" }],
  conds: [{ t: "Leave Type", f: "code", type: "text" }],
  fields: [
    { k: "name_en", t: "Leave Type", type: "select", opts: LEAVE_NAMES, req: true, edit: false },
    { k: "annual_quota_days", t: "Days per Year", type: "number", req: true },
    { k: "max_balance_days", t: "Carry Forward Limit (days)", type: "number" },
    { k: "is_encashable", t: "Encashable", type: "bool" },
    { k: "pay_rule", t: "Pay", type: "select", opts: [["full", "Full"], ["half", "Half-average"], ["none", "Without pay"]], req: true },
  ],
  status: (r) => (r.is_active === false ? "Inactive" : "Active"),
  editable: always,
  links: [{ label: "Leave Account", key: "leave.acc" }],
};

// --- Training --------------------------------------------------------------------------------

export const TRAINING_CALENDAR: RegisterDef = {
  key: "train.cal",
  title: "Yearly Training Calendar",
  sub: "",
  url: REG("train.cal"),
  resource: "training",
  cols: [text("course_title_en", "Course Title", "course"), text("trainee_level", "Level of Trainee"), text("duration_days", "Duration (days)"), text("planned_batches", "No. of Batches"), text("trainees_per_batch", "Trainees per Batch")],
  conds: [{ t: "Course Title", f: "course", type: "text" }, { t: "Year", f: "year", type: "int" }],
  fields: [
    { k: "course_id", t: "Course Title", type: "lookup", lookup: "training_courses", disp: "course_title_en", req: true, edit: false },
    { k: "trainee_level", t: "Level of Trainee" },
    { k: "duration_days", t: "Duration (days)", type: "number", req: true },
    { k: "planned_batches", t: "No. of Batches", type: "number" },
    { k: "trainees_per_batch", t: "Trainees per Batch", type: "number" },
    { k: "total_trainees", t: "Total no. of Trainee", type: "number", show: true },
    { k: "comments", t: "Comments", type: "area" },
  ],
  status: (r) => capText(r.status),
  editable: st("draft"),
  // Batches, nominations, orders, release and certificates (spec 10 d-g).
  links: [{ label: "Batches and nominations", key: "train.batch" }],
};

export const TRAINING_HISTORY: RegisterDef = {
  key: "train.hist",
  title: "Employee Training History",
  sub: "",
  url: REG("train.hist"),
  resource: "training",
  cols: [EMP_NAME, text("designation_short_name", "Designation"), text("course_title", "Course Title", "course"), text("duration_text", "Duration of Training"), text("institute", "Name of Institute"), date("from_date", "Start Date", "from_date")],
  conds: [NAME_COND, { t: "Course Title", f: "course", type: "text" }, { t: "Start Date", f: "from_date", type: "date" }],
  fields: [
    EMP_FIELD,
    DESIG_AUTO,
    { k: "course_title", t: "Course Title", req: true, help: "Training / Workshop / Seminar" },
    { k: "title_text", t: "Title" },
    { k: "duration_text", t: "Duration of Training" },
    { k: "institute_text", t: "Name of Institute", disp: "institute" },
    { k: "from_date", t: "Start Date", type: "date" },
    { k: "training_type", t: "Type", type: "select", opts: [["in_house", "In-house"], ["external", "External"]] },
    { k: "feedback_score", t: "Feedback / Effectiveness", type: "number", min: 0, max: 100 },
    { k: "evaluation_text", t: "Evaluation" },
    { k: "remarks", t: "Comments", type: "area" },
  ],
  status: noStatus,
  editable: (r) => r.editable === true,
  links: [{ label: "Feedback", key: "train.fb" }],
  emp: ["employee"],
};

const STAGE: Record<string, string> = { submitted: "Requisition", accepted: "Nominated", fulfilled: "Training Order", rejected: "Rejected" };

export const TRAINING_REQUISITION: RegisterDef = {
  key: "train.rq",
  title: "Requisition and Nomination",
  sub: "",
  url: REG("train.rq"),
  resource: "training",
  cols: [EMP_NAME, text("office_name_en", "Present Working Place"), text("course_title_en", "Course Title"), text("duration_text", "Duration of Training"), { t: "Stage", k: "status", fmt: (r) => STAGE[String(r.status)] ?? capText(r.status) }],
  conds: [NAME_COND, { t: "Course Title", f: "course", type: "uuid", lookup: "training_courses" }],
  fields: [
    EMP_FIELD,
    { k: "office_name_en", t: "Present Working Place", auto: { from: "employee_id", path: "posting.office_name_en" } },
    { k: "course_id", t: "Course Title", type: "lookup", lookup: "training_courses", disp: "course_title_en", req: true, edit: false },
    { k: "duration_text", t: "Duration of Training", show: true },
    { k: "status", t: "Stage", type: "select", opts: Object.entries(STAGE), show: true },
    { k: "reason", t: "Comments", type: "area" },
  ],
  status: noStatus,
  editable: st("submitted"),
  links: [{ label: "Batches and nominations", key: "train.batch" }],
  actions: [
    act("Accept", "accept", "approve", st("submitted"), { ask: [ASK_NOTE], pri: true }),
    act("Reject", "reject", "approve", st("submitted"), { ask: [ASK_NOTE_REQ], bad: true }),
    act("Fulfilled", "fulfil", "edit", st("accepted")),
  ],
  emp: ["employee"],
};

// --- Medical -----------------------------------------------------------------------------

export const CLAIM_RULES: RegisterDef = {
  key: "med.rules",
  title: "Claim Types and Rules",
  sub: "",
  url: REG("med.rules"),
  resource: "medical_claims",
  cols: [text("claim_type_name_en", "Claim Type"), text("eligible_scale", "Eligible Scale"), money("max_per_claim_poisha", "Maximum Claim Amount")],
  conds: [{ t: "Claim Type", f: "claim_type", type: "uuid", lookup: "medical_claim_types" }],
  fields: [
    { k: "claim_type_id", t: "Claim Type", type: "lookup", lookup: "medical_claim_types", disp: "claim_type_name_en", req: true, edit: false },
    { k: "eligible_scale", t: "Eligible Scale", edit: false },
    { k: "max_per_claim_poisha", t: "Maximum Claim Amount", type: "money" },
    { k: "remarks", t: "Rule Description", type: "area" },
  ],
  status: noStatus,
  editable: always,
  // The claim types themselves are a master (spec 11 a).
  links: [{ label: "Claim types", key: "set.claimtypes" }],
};

const CLAIM_STATUS: Record<string, string> = { submitted: "Submitted", checked: "Submitted", approved: "Passed", paid: "Passed", rejected: "Rejected", withdrawn: "Withdrawn" };

export const CLAIMS: RegisterDef = {
  key: "med.reg",
  title: "Claim Register",
  sub: "",
  url: REG("med.reg"),
  resource: "medical_claims",
  cols: [EMP_NAME, text("claim_type_name_en", "Claim Type"), date("claim_date", "Date of Claim"), money("claimed_amount_poisha", "Claim Amount"), money("passed_amount_poisha", "Amount Passed"), { t: "Status", k: "status", fmt: (r) => CLAIM_STATUS[String(r.status)] ?? "" }],
  conds: [NAME_COND, { t: "Claim Type", f: "type", type: "uuid", lookup: "medical_claim_types" }],
  fields: [
    EMP_FIELD,
    { k: "claim_type_id", t: "Claim Type", type: "lookup", lookup: "medical_claim_types", disp: "claim_type_name_en", req: true, edit: false },
    { k: "claim_date", t: "Date of Claim", type: "date", req: true, edit: false },
    { k: "claimed_amount_poisha", t: "Claim Amount", type: "money", req: true },
    { k: "passed_amount_poisha", t: "Amount Passed", type: "money", show: true },
    { k: "status", t: "Status", type: "select", opts: Object.entries(CLAIM_STATUS), show: true },
    { k: "comments", t: "Comments", type: "area", edit: false },
  ],
  status: noStatus,
  editable: st("submitted"),
  actions: [
    act("Calculate", "calculate", "edit", st("submitted", "checked")),
    act("Check", "check", "edit", st("submitted")),
    act("Approve", "approve", "approve", st("checked"), { ask: [{ k: "passed_amount_poisha", t: "Amount Passed", type: "money", req: true }, { k: "deduction_reason", t: "Deduction reason", type: "area" }], pri: true }),
    act("Reject", "reject", "approve", st("submitted", "checked"), { ask: [ASK_REJECT], bad: true }),
    act("Paid", "pay", "approve", st("approved"), { ask: [...ASK_PAID.slice(0, 1), { k: "paid_via", t: "Paid via", type: "select", opts: opts(["payroll", "bank", "cash"]), req: true }, ASK_PAID[1] as FieldDef] }),
    act("Withdraw", "withdraw", "edit", st("submitted"), { bad: true }),
  ],
  emp: ["employee"],
};

// --- Achievement and reward ---------------------------------------------------------------

function achievement(key: "ach.a" | "ach.r", title: string, subject: string, when: string): RegisterDef {
  return {
    key,
    title,
    sub: "",
    url: REG(key),
    resource: "rewards",
    cols: [EMP_NAME, text("designation_short_name", "Designation"), text("office_name_en", "Place of Posting"), text("subject", subject), date("achievement_date", when, "date")],
    conds: [NAME_COND, { t: "Place of Posting", f: "office", type: "uuid", lookup: "offices" }, { t: when, f: "date", type: "date" }],
    fields: [
      EMP_FIELD,
      DESIG_AUTO,
      { ...PLACE_AUTO, k: "office_name_en" },
      { k: "subject", t: subject, req: true },
      { k: "achievement_date", t: when, type: "date" },
      { k: "details", t: "Comments", type: "area" },
    ],
    actions: [act("Issue", "issue", "approve", st("draft"), { pri: true }), act("Cancel", "cancel", "edit", st("draft"), { bad: true })],
    emp: ["employee"],
  };
}

export const ACHIEVEMENT = achievement("ach.a", "Special Achievement", "Subject of Achievement", "Date of Achievement");
export const REWARD = achievement("ach.r", "Reward", "Subject of Reward", "Date of Reward");

