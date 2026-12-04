// Joining & Release (design module "join"), on the spec 34 APIs. Fields, labels, order and
// list columns are those of the design file; values it does not ask for (order date, post,
// office) are filled by the backend from the employee's present posting.

import type { ActionDef, FieldDef, RegisterDef } from "@/components/Register";
import { fmtD } from "@/lib/format";

const draft = (r: Record<string, unknown>) => r.status === "draft";
const issued = (r: Record<string, unknown>) => r.status === "issued";
const open = (r: Record<string, unknown>) => r.status === "draft" || r.status === "issued" || r.status === "released";

const REASON: FieldDef[] = [{ k: "reason", t: "Reason", type: "area", req: true }];
const ISSUE: ActionDef = { label: "Issue", path: "issue", when: draft, perm: "approve", pri: true };
const CANCEL: ActionDef = { label: "Cancel", path: "cancel", when: open, perm: "edit", ask: REASON, bad: true };

const EMP = (from = "employee_id") => ({ from, path: "posting.designation_short_name" });
const OFFICE = (from = "employee_id") => ({ from, path: "posting.office_name_en" });

export const APPOINTMENT: RegisterDef = {
  key: "join.appt",
  title: "Appointment",
  sub: "",
  url: "/api/v1/appointments",
  resource: "service_events",
  cols: [
    { t: "Appointment No.", k: "order_no", sort: "order_no" },
    { t: "Appointment Date", k: "order_date", kind: "date", sort: "order_date" },
    { t: "Employee Name", k: "candidate_name_en", sort: "candidate_name" },
    { t: "Father's Name", k: "father_name_en" },
    { t: "Date of Joining", k: "join_by_date", kind: "date", sort: "join_by_date", fmt: (r) => fmtD(String(r.joined_on ?? r.join_by_date ?? "")) },
    { t: "Place of Posting", k: "office_name_en" },
  ],
  conds: [
    { t: "Appointment No.", f: "order_no", type: "text" },
    { t: "Appointment Date", f: "order_date", type: "date" },
    { t: "Employee Name", f: "candidate_name", type: "text" },
    { t: "Date of Joining", f: "join_by_date", type: "date" },
    { t: "Place of Posting", f: "office", type: "uuid", lookup: "offices" },
  ],
  fields: [
    { k: "order_no", t: "Appointment No.", req: true, edit: false },
    { k: "order_date", t: "Appointment Date", type: "date", req: true },
    { k: "candidate_name_en", t: "Employee Name", req: true },
    { k: "father_name_en", t: "Father's Name" },
    { k: "address_text", t: "Address", type: "area" },
    { k: "join_by_date", t: "Date of Joining", type: "date", req: true },
    { k: "office_id", t: "Place of Posting", type: "lookup", lookup: "offices", disp: "office_name_en" },
    { k: "comments", t: "Comments", type: "area" },
  ],
  actions: [ISSUE, { label: "Lapse", path: "lapse", when: issued, perm: "edit" }, CANCEL],
};

export const TRANSFER: RegisterDef = {
  key: "join.trf",
  title: "Transfer Posting",
  sub: "",
  url: "/api/v1/transfer-orders",
  resource: "transfers",
  emp: ["employee"],
  cols: [
    { t: "Order No.", k: "order_no", sort: "order_no" },
    { t: "Date of Transfer", k: "order_date", kind: "date", sort: "order_date" },
    { t: "Employee Name", k: "employee_name_en", sort: "employee_name" },
    { t: "Present Place of Posting", k: "from_office_name_en" },
    { t: "Present Designation", k: "from_designation_short_name" },
    { t: "Transfer Place", k: "to_office_name_en" },
  ],
  conds: [
    { t: "Order No.", f: "order_no", type: "text" },
    { t: "Date of Transfer", f: "order_date", type: "date" },
    { t: "Employee Name", f: "employee_name", type: "text" },
    { t: "Present Place of Posting", f: "from_office", type: "uuid", lookup: "offices" },
    { t: "Transfer Place", f: "to_office", type: "uuid", lookup: "offices" },
    { t: "Joining Date at Transfer Place", f: "joined_on", type: "date" },
  ],
  fields: [
    { k: "order_no", t: "Order No.", req: true, edit: false },
    { k: "order_date", t: "Date of Transfer", type: "date", req: true },
    { k: "employee_id", t: "Employee Name", type: "employee", disp: "employee_name_en", req: true, edit: false },
    { k: "from_office_name_en", t: "Present Place of Posting", auto: OFFICE() },
    { k: "from_designation_short_name", t: "Present Designation", auto: EMP() },
    { k: "to_office_id", t: "Transfer Place", type: "lookup", lookup: "offices", disp: "to_office_name_en", req: true },
    { k: "to_designation_id", t: "Transfer Designation", type: "lookup", lookup: "designations", disp: "to_designation_short_name" },
    { k: "release_order_no", t: "Release Order No." },
    { k: "joined_on", t: "Joining Date at Transfer Place", type: "date", show: true },
    { k: "comments", t: "Comments", type: "area" },
  ],
  actions: [
    ISSUE,
    { label: "Release", path: "release", when: issued, perm: "edit", ask: [{ k: "release_date", t: "Release Date", type: "date", req: true }] },
    { label: "Join", path: "join", when: (r) => r.status === "released", perm: "edit", pri: true, ask: [{ k: "joined_on", t: "Joining Date at Transfer Place", type: "date", req: true }] },
    CANCEL,
  ],
};

export const PROMOTION_JOINING: RegisterDef = {
  key: "join.pj",
  title: "Promotion Joining",
  sub: "",
  url: "/api/v1/promotion-orders",
  resource: "promotions",
  emp: ["employee"],
  cols: [
    { t: "Employee Name", k: "employee_name_en", sort: "employee_name" },
    { t: "Date of Promotion", k: "promotion_effective_date", kind: "date" },
    { t: "Present Designation", k: "from_designation_short_name" },
    { t: "Promoted Designation", k: "to_designation_short_name" },
    { t: "Place of Posting", k: "to_office_name_en" },
    { t: "Date of Joining", k: "joined_on", kind: "date", sort: "joined_on" },
  ],
  conds: [
    { t: "Employee Name", f: "employee_name", type: "text" },
    { t: "Promoted Designation", f: "to_designation", type: "uuid", lookup: "designations" },
    { t: "Place of Posting", f: "to_office", type: "uuid", lookup: "offices" },
    { t: "Date of Joining", f: "joined_on", type: "date" },
  ],
  fields: [
    { k: "employee_id", t: "Employee Name", type: "employee", disp: "employee_name_en", req: true, edit: false },
    { k: "promotion_effective_date", t: "Date of Promotion", type: "date", req: true },
    { k: "from_designation_short_name", t: "Present Designation", auto: EMP() },
    { k: "to_designation_id", t: "Promoted Designation", type: "lookup", lookup: "designations", disp: "to_designation_short_name", req: true },
    { k: "to_office_id", t: "Place of Posting", type: "lookup", lookup: "offices", disp: "to_office_name_en" },
    { k: "joined_on", t: "Date of Joining", type: "date", show: true },
    { k: "comments", t: "Comments", type: "area" },
  ],
  actions: [
    ISSUE,
    {
      label: "Join",
      path: "join",
      when: (r) => r.status === "released" || (r.status === "issued" && r.to_office_id === r.from_office_id),
      perm: "edit",
      pri: true,
      ask: [{ k: "joined_on", t: "Date of Joining", type: "date", req: true }],
    },
    CANCEL,
  ],
};

export const PROMOTION_RELEASE: RegisterDef = {
  ...PROMOTION_JOINING,
  key: "join.pr",
  emp: undefined,
  title: "Promotion Release",
  cols: [
    { t: "Employee Name", k: "employee_name_en", sort: "employee_name" },
    { t: "Present Designation", k: "from_designation_short_name" },
    { t: "Promoted Designation", k: "to_designation_short_name" },
    { t: "Place of Posting", k: "to_office_name_en" },
    { t: "Date of Release", k: "release_date", kind: "date", sort: "release_date" },
  ],
  conds: [
    { t: "Employee Name", f: "employee_name", type: "text" },
    { t: "Promoted Designation", f: "to_designation", type: "uuid", lookup: "designations" },
    { t: "Place of Posting", f: "to_office", type: "uuid", lookup: "offices" },
    { t: "Date of Release", f: "release_date", type: "date" },
  ],
  fields: [
    { k: "employee_id", t: "Employee Name", type: "employee", disp: "employee_name_en", req: true, edit: false },
    { k: "from_designation_short_name", t: "Present Designation", auto: EMP() },
    { k: "to_designation_id", t: "Promoted Designation", type: "lookup", lookup: "designations", disp: "to_designation_short_name", req: true },
    { k: "to_office_id", t: "Place of Posting", type: "lookup", lookup: "offices", disp: "to_office_name_en" },
    { k: "release_date", t: "Date of Release", type: "date", show: true },
    { k: "comments", t: "Comments", type: "area" },
  ],
  actions: [
    ISSUE,
    { label: "Release", path: "release", when: issued, perm: "edit", pri: true, ask: [{ k: "release_date", t: "Date of Release", type: "date", req: true }] },
    CANCEL,
  ],
};

export const HANDOVER: RegisterDef = {
  key: "join.chg",
  title: "Charge Hand Over / Take Over",
  sub: "",
  url: "/api/v1/charge-handovers",
  resource: "service_events",
  emp: ["handed_over_by", "taken_over_by"],
  cols: [
    { t: "Handing Over Employee", k: "handed_over_by_name_en" },
    { t: "Handing Over Designation", k: "handed_over_by_designation" },
    { t: "Taking Over Employee", k: "taken_over_by_name_en" },
    { t: "Taking Over Designation", k: "taken_over_by_designation" },
    { t: "Office / Branch Name", k: "office_name_en" },
    { t: "Charge Date", k: "handover_date", kind: "date", sort: "handover_date" },
  ],
  conds: [
    { t: "Office / Branch Name", f: "office", type: "uuid", lookup: "offices" },
    { t: "Charge Date", f: "handover_date", type: "date" },
  ],
  fields: [
    { k: "handed_over_by", t: "Handing Over Employee", type: "employee", disp: "handed_over_by_name_en", req: true },
    { k: "handed_over_by_designation", t: "Handing Over Designation", auto: EMP("handed_over_by") },
    { k: "taken_over_by", t: "Taking Over Employee", type: "employee", disp: "taken_over_by_name_en", req: true },
    { k: "taken_over_by_designation", t: "Taking Over Designation", auto: EMP("taken_over_by") },
    { k: "office_id", t: "Office / Branch Name", type: "lookup", lookup: "offices", disp: "office_name_en" },
    { k: "handover_date", t: "Charge Date", type: "date" },
    { k: "remarks", t: "Comments", type: "area" },
  ],
  actions: [
    { label: "Complete", path: "complete", when: draft, perm: "edit", pri: true },
    { label: "Cancel", path: "cancel", when: draft, perm: "edit", ask: REASON, bad: true },
  ],
};
