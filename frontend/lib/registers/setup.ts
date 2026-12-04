// GAP-06 (spec 906): administration and setup screens on the existing APIs of specs 32 and 36 -
// offices, departments, master lists, approval rules, attendance shifts, holidays and devices.

import type { ColDef, CondDef, FieldDef, RegisterDef } from "@/components/Register";
import { act, coded, date, money, opts, ro, text } from "./common";

export const SETUP_LINKS = [
  { label: "Offices", key: "set.offices" },
  { label: "Departments", key: "set.depts" },
  { label: "Designations", key: "set.designations" },
  { label: "Posts", key: "set.posts" },
  { label: "Other lists", key: "set.classes" },
  { label: "Approval rules", key: "set.rules" },
  { label: "Shifts", key: "set.shifts" },
  { label: "Holidays", key: "set.holidays" },
  { label: "Attendance devices", key: "set.devices" },
  { label: "Medical claim types", key: "set.claimtypes" },
  { label: "Pay scales", key: "set.payscales" },
  { label: "Menu builder", key: "set.menus" },
  { label: "Field rules", key: "set.fieldrules" },
  { label: "Field help", key: "set.help" },
];
const links = (self: string) => SETUP_LINKS.filter((l) => l.key !== self);
const active = (r: Record<string, unknown>) => (r.is_active === false ? "Inactive" : "Active");
const ACTIVE_COND: CondDef = { t: "Active", f: "active", type: "uuid", opts: [["true", "Yes"], ["false", "No"]] };
const LEVELS: [string, string][] = [["head_office", "Head Office"], ["division", "Division"], ["zone", "Zone"], ["branch", "Branch"]];

export const OFFICES: RegisterDef = {
  key: "set.offices",
  title: "Offices",
  sub: "Head Office, divisions, zones and branches (the office hierarchy that limits what each user sees). Close an office instead of deleting it.",
  url: "/api/v1/admin/offices",
  resource: "organisation",
  cols: [text("office_code", "Code", "code"), text("name_en", "Office", "name"), coded("office_level", "Level"), text("parent_name_en", "Under"), text("district_name_en", "District"), date("opened_on", "Opened", "opened_on")],
  conds: [{ t: "Level", f: "level", type: "text", opts: LEVELS }, { t: "Under", f: "parent", type: "uuid", lookup: "offices" }, ACTIVE_COND],
  fields: [
    { k: "office_code", t: "Code", req: true, edit: false },
    { k: "name_en", t: "Office name", req: true },
    { k: "name_bn", t: "Name (Bengali)" },
    { k: "office_level", t: "Level", type: "select", opts: LEVELS, req: true, edit: false },
    { k: "parent_id", t: "Under (parent office)", type: "lookup", lookup: "offices", disp: "parent_name_en" },
    { k: "geo_district_id", t: "District", type: "lookup", lookup: "geo_districts", disp: "district_name_en" },
    { k: "address_line", t: "Address", type: "area" },
    { k: "phone", t: "Phone" },
    { k: "email", t: "Email" },
    { k: "opened_on", t: "Opened on", type: "date" },
  ],
  status: active,
  editable: (r) => r.is_active !== false,
  links: links("set.offices"),
  actions: [act("Close office", "close", "edit", (r) => r.is_active !== false, { ask: [{ k: "closed_on", t: "Closed on", type: "date", req: true }], bad: true })],
};

export const DEPARTMENTS: RegisterDef = {
  key: "set.depts",
  title: "Departments",
  sub: "Departments of each office (mainly Head Office).",
  url: "/api/v1/admin/departments",
  resource: "organisation",
  cols: [text("dept_code", "Code", "code"), text("name_en", "Department", "name")],
  conds: [{ t: "Office", f: "office", type: "uuid", lookup: "offices" }, ACTIVE_COND],
  fields: [
    { k: "dept_code", t: "Code", req: true, edit: false },
    { k: "name_en", t: "Department", req: true },
    { k: "name_bn", t: "Name (Bengali)" },
    { k: "office_id", t: "Office", type: "lookup", lookup: "offices", req: true, edit: false },
    { k: "parent_department_id", t: "Under (department)", type: "lookup", lookup: "departments" },
    { k: "is_active", t: "Active", type: "bool", create: false },
  ],
  status: active,
  editable: () => true,
  links: links("set.depts"),
};

function master(key: string, path: string, title: string, code: string, extra: FieldDef[] = [], cols: ColDef[] = []): RegisterDef {
  return {
    key,
    title,
    sub: "Master list used by the drop-downs. Items are deactivated, never deleted.",
    url: `/api/v1/admin/masters/${path}`,
    resource: "masters",
    cols: [text(code, "Code", "code"), text("name_en", "Name", "name"), text("name_bn", "Name (Bengali)"), ...cols, text("sort_order", "Order", "sort_order")],
    conds: [ACTIVE_COND],
    fields: [
      { k: code, t: "Code", req: true, edit: false, help: "Lower case letters, digits and _ ." },
      { k: "name_en", t: "Name", req: true },
      { k: "name_bn", t: "Name (Bengali)" },
      ...extra,
      { k: "sort_order", t: "Order in lists", type: "number" },
    ],
    status: active,
    editable: (r) => r.is_active !== false,
    links: [...links(key === "set.designations" || key === "set.posts" ? key : "set.classes"), ...MASTER_TABS.filter((m) => m.key !== key && !["set.designations", "set.posts"].includes(m.key))],
    actions: [act("Deactivate", "deactivate", "edit", (r) => r.is_active !== false, { bad: true })],
  };
}

const MASTER_TABS = [
  { label: "Employee classes", key: "set.classes" },
  { label: "Employment statuses", key: "set.statuses" },
  { label: "Quota types", key: "set.quotas" },
  { label: "Religions", key: "set.religions" },
  { label: "Exam levels", key: "set.exams" },
  { label: "Education boards", key: "set.boards" },
];

export const MASTER_REGISTERS: RegisterDef[] = [
  master("set.designations", "designations", "Designations", "desig_code", [
    { k: "short_name", t: "Short name (MD, GM, SPO ...)" },
    { k: "default_grade_no", t: "Grade", type: "number" },
    { k: "rank_order", t: "Rank (seniority order)", type: "number" },
    { k: "staff_category", t: "Category (officer / staff)", type: "select", opts: [["officer", "Officer"], ["staff", "Staff"]] },
    { k: "cadre", t: "Cadre" },
    { k: "grade_confirmed", t: "Grade confirmed by RAKUB", type: "bool" },
  ], [text("short_name", "Short name"), text("default_grade_no", "Grade")]),
  master("set.posts", "posts", "Posts", "post_code", [{ k: "is_head_of_office", t: "Head of office", type: "bool" }]),
  master("set.classes", "employee_classes", "Employee Classes", "class_code", [{ k: "is_regular", t: "Regular", type: "bool" }]),
  master("set.statuses", "employment_statuses", "Employment Statuses", "status_code", [
    { k: "status_kind", t: "Kind", type: "select", opts: opts(["active", "suspended", "prl", "separated"]) },
    { k: "draws_salary", t: "Draws salary", type: "bool" },
  ]),
  master("set.quotas", "quota_types", "Quota Types", "quota_code"),
  master("set.religions", "religions", "Religions", "religion_code"),
  master("set.exams", "exam_levels", "Exam Levels", "level_code", [{ k: "level_rank", t: "Rank", type: "number" }, { k: "needs_board", t: "Needs a board", type: "bool" }]),
  master("set.boards", "education_boards", "Education Boards", "board_code"),
];

export const APPROVAL_RULES: RegisterDef = {
  key: "set.rules",
  title: "Approval Rules",
  sub: "Which changes need a second person's approval (maker-checker) and who approves them; optional amount limit.",
  url: "/api/v1/admin/approval-rules",
  resource: "users_roles",
  cols: [text("resource_code", "Module (resource)", "resource"), coded("action", "Action"), text("approver_role_code", "Approver role", "role"), { t: "Needs approval", k: "requires_approval", fmt: (r) => (r.requires_approval ? "Yes" : "No") }, money("max_amount_poisha", "Amount limit")],
  conds: [{ t: "Module", f: "resource", type: "text" }, { t: "Action", f: "action", type: "text", opts: opts(["create", "edit", "deactivate"]) }],
  fields: [
    { k: "resource_code", t: "Module (resource code)", req: true, edit: false, help: "e.g. employee_records, masters, system_parameters." },
    { k: "action", t: "Action", type: "select", opts: opts(["create", "edit", "deactivate"]), req: true, edit: false },
    { k: "approver_role_code", t: "Approver role code", req: true, edit: false },
    { k: "requires_approval", t: "Needs approval", type: "bool" },
    { k: "max_amount_poisha", t: "Amount limit (CONFIRM WITH RAKUB)", type: "money" },
  ],
  status: () => "",
  editable: () => true,
  links: links("set.rules"),
};

export const SHIFTS: RegisterDef = {
  key: "set.shifts",
  title: "Shifts",
  sub: "Office hours and grace minutes used to process attendance.",
  url: "/api/v1/attendance/shifts",
  resource: "attendance",
  cols: [text("shift_code", "Code", "code"), text("name_en", "Shift"), text("start_time", "Start"), text("end_time", "End"), text("late_grace_minutes", "Late grace (min)"), text("early_grace_minutes", "Early grace (min)")],
  conds: [ACTIVE_COND],
  fields: [
    { k: "shift_code", t: "Code", req: true, edit: false },
    { k: "name_en", t: "Shift", req: true },
    { k: "start_time", t: "Start (HH:MM)", req: true },
    { k: "end_time", t: "End (HH:MM)", req: true },
    { k: "late_grace_minutes", t: "Late grace (minutes)", type: "number" },
    { k: "early_grace_minutes", t: "Early grace (minutes)", type: "number" },
    { k: "sort_order", t: "Order", type: "number" },
    { k: "is_active", t: "Active", type: "bool", create: false },
  ],
  status: active,
  editable: () => true,
  links: links("set.shifts"),
};

export const HOLIDAYS: RegisterDef = {
  key: "set.holidays",
  title: "Holidays",
  sub: "Public, bank, optional and special holidays (all offices, or one office).",
  url: "/api/v1/attendance/holidays",
  resource: "attendance",
  cols: [date("holiday_date", "Date", "date"), text("name_en", "Holiday"), coded("holiday_kind", "Kind"), text("office_name_en", "Office (empty = all)")],
  conds: [{ t: "Year", f: "year", type: "int" }, { t: "Kind", f: "kind", type: "text", opts: opts(["public", "bank", "optional", "special"]) }, { t: "Office", f: "office", type: "uuid", lookup: "offices" }],
  fields: [
    { k: "holiday_date", t: "Date", type: "date", req: true },
    { k: "name_en", t: "Holiday", req: true },
    { k: "name_bn", t: "Name (Bengali)" },
    { k: "holiday_kind", t: "Kind", type: "select", opts: opts(["public", "bank", "optional", "special"]), req: true },
    { k: "office_id", t: "Office (empty = all offices)", type: "lookup", lookup: "offices", disp: "office_name_en", edit: false },
  ],
  status: () => "",
  editable: () => true,
  links: links("set.holidays"),
};

export const DEVICES: RegisterDef = {
  key: "set.devices",
  title: "Attendance Devices",
  sub: "Biometric, smart-card and computer-login devices. Rotate a key to give the device its secret (shown once); the device then sends punches to /api/v1/devices/punches.",
  url: "/api/v1/attendance/devices",
  resource: "attendance",
  cols: [text("device_code", "Code", "code"), coded("device_kind", "Kind"), text("office_name_en", "Office"), text("serial_no", "Serial no."), text("ip_address", "IP address"), date("last_sync_at", "Last push"), date("api_key_set_at", "Key set")],
  conds: [{ t: "Kind", f: "kind", type: "text", opts: opts(["biometric", "smart_card", "computer_login", "mobile_gps"]) }, { t: "Office", f: "office", type: "uuid", lookup: "offices" }, ACTIVE_COND],
  fields: [
    { k: "device_code", t: "Code", req: true, edit: false },
    { k: "device_kind", t: "Kind", type: "select", opts: opts(["biometric", "smart_card", "computer_login", "mobile_gps"]), req: true, edit: false },
    { k: "office_id", t: "Office", type: "lookup", lookup: "offices", disp: "office_name_en" },
    { k: "serial_no", t: "Serial no." },
    { k: "ip_address", t: "IP address" },
    { k: "is_active", t: "Active", type: "bool", create: false },
    ro("last_sync_at", "Last push"),
  ],
  status: active,
  editable: () => true,
  links: links("set.devices"),
  actions: [act("Rotate key", "rotate-key", "edit", (r) => r.is_active !== false, { result: (a) => `Device key: ${String(a.api_key ?? "")}` })],
};

// Medical claim types (spec 11 a: definition of the types of claims).
export const CLAIM_TYPES: RegisterDef = {
  key: "set.claimtypes",
  title: "Medical Claim Types",
  sub: "",
  url: "/api/v1/registers/set.claimtypes",
  resource: "medical_claims",
  cols: [text("claim_type_code", "Code", "code"), text("name_en", "Claim Type"), text("description", "Rule Description")],
  conds: [ACTIVE_COND],
  fields: [
    { k: "claim_type_code", t: "Code", req: true, edit: false },
    { k: "name_en", t: "Claim Type", req: true },
    { k: "name_bn", t: "Name (Bengali)" },
    { k: "description", t: "Rule Description", type: "area" },
    { k: "needs_hospital", t: "Hospital treatment needed", type: "bool" },
    { k: "sort_order", t: "Order in lists", type: "number" },
    { k: "is_active", t: "Active", type: "bool", create: false },
  ],
  status: active,
  editable: () => true,
  links: [{ label: "Claim Types and Rules", key: "med.rules" }],
};

export const SETUP_REGISTERS: RegisterDef[] = [OFFICES, DEPARTMENTS, ...MASTER_REGISTERS, APPROVAL_RULES, SHIFTS, HOLIDAYS, DEVICES, CLAIM_TYPES];
