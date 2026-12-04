// Shared pieces of the register definitions (spec 35 screens).

import type { ActionDef, ColDef, CondDef, FieldDef, Row } from "@/components/Register";

export const REG = (key: string) => `/api/v1/registers/${key}`;

const cap = (s: string) => s.replace(/_/g, " ").replace(/^./, (c) => c.toUpperCase());

/** Option pairs [value, label] from codes ("show_cause_issued" -> "Show cause issued"). */
export const opts = (codes: string[]): [string, string][] => codes.map((c) => [c, cap(c)]);

/** Row predicate: the status is one of these. */
export const st =
  (...s: string[]) =>
  (r: Row) =>
    s.includes(String(r.status));

export const capText = (v: unknown) => (typeof v === "string" ? cap(v) : "");
export const statusOf = (r: Row) => capText(r.status);
export const noStatus = () => "";
export const never = () => false;
export const always = () => true;

export const EMP_COLS: ColDef[] = [
  { t: "Employee ID", k: "employee_no", sort: "employee_no" },
  { t: "Employee Name", k: "employee_name_en", sort: "employee_name" },
];
export const DESIG_COL: ColDef = { t: "Designation", k: "designation_short_name" };

export const EMP_FIELD: FieldDef = {
  k: "employee_id",
  t: "Employee Name",
  type: "employee",
  disp: "employee_name_en",
  req: true,
  edit: false,
};
export const EMP_VIEW: FieldDef[] = [
  { k: "employee_no", t: "Employee ID", viewOnly: true },
  { k: "designation_short_name", t: "Designation", viewOnly: true },
  { k: "posting_office_name_en", t: "Place of Posting", viewOnly: true },
];
export const EMP_CONDS: CondDef[] = [
  { t: "Employee Name", f: "employee_name", type: "text" },
  { t: "Employee ID", f: "employee_no", type: "text" },
];

export const NEXT_NO = "Leave empty to take the next number.";

/** Read-only field shown in the view drawer. */
export const ro = (k: string, t: string, type?: FieldDef["type"]): FieldDef => ({ k, t, type, viewOnly: true });

export const money = (k: string, t: string): ColDef => ({ t, k, kind: "money" });
export const date = (k: string, t: string, sort?: string): ColDef => ({ t, k, kind: "date", sort });
export const x100 = (k: string, t: string): ColDef => ({
  t,
  k,
  kind: "num",
  fmt: (r) => (r[k] === null || r[k] === undefined ? "" : (Number(r[k]) / 100).toFixed(2)),
});
export const text = (k: string, t: string, sort?: string): ColDef => ({ t, k, sort });
export const coded = (k: string, t: string): ColDef => ({ t, k, fmt: (r) => capText(r[k]) });

export const ASK_NOTE: FieldDef = { k: "decision_note", t: "Decision note", type: "area" };
export const ASK_NOTE_REQ: FieldDef = { ...ASK_NOTE, req: true };
export const ASK_REJECT: FieldDef = { k: "reject_reason", t: "Reason", type: "area", req: true };
export const ASK_PAID: FieldDef[] = [
  { k: "paid_on", t: "Paid on", type: "date", req: true },
  { k: "payment_ref", t: "Payment reference" },
];

export const act = (
  label: string,
  path: string,
  perm: ActionDef["perm"],
  when: (r: Row) => boolean,
  more: Partial<ActionDef> = {},
): ActionDef => ({ label, path, perm, when, ...more });
