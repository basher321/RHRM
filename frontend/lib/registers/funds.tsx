// Provident fund, PF advance, final PF grant, loans, superannuation, welfare, pay fixation,
// salary, TA bill, income tax, complaint / audit and disciplinary registers (spec 35).

import { Children } from "@/components/Children";
import type { FieldDef, RegisterDef } from "@/components/Register";
import { moneyPoisha } from "@/lib/format";
import {
  act,
  always,
  ASK_PAID,
  ASK_REJECT,
  capText,
  coded,
  date,
  DESIG_COL,
  EMP_COLS,
  EMP_CONDS,
  EMP_FIELD,
  EMP_VIEW,
  money,
  never,
  NEXT_NO,
  noStatus,
  opts,
  REG,
  ro,
  st,
  text,
  x100,
} from "./common";

const PF_ACCOUNT: FieldDef = { k: "account_id", t: "Index No.", type: "lookup", lookup: "pf_accounts", disp: "index_no", req: true, edit: false };
const EMP_NAME = text("employee_name_en", "Employee Name", "employee_name");
const NAME_COND = { t: "Employee Name", f: "employee_name", type: "text" as const };
const DESIG_AUTO: FieldDef = { k: "designation_short_name", t: "Designation", auto: { from: "employee_id", path: "posting.designation_short_name" } };
const DESIG_AUTO_LAST: FieldDef = { ...DESIG_AUTO, t: "Last Designation" };

// --- Provident fund --------------------------------------------------------------------------

export const PF_INDEX: RegisterDef = {
  key: "pf.idx",
  title: "New Indexing Register",
  sub: "",
  url: REG("pf.idx"),
  resource: "provident_fund",
  cols: [text("index_no", "Index No. (Alphabet + no.)", "index_no"), EMP_NAME, text("father_name_en", "Father's Name"), text("mother_name_en", "Mother's / Spouse's Name"), text("designation_short_name", "Designation"), date("date_of_birth", "Date of Birth")],
  conds: [{ t: "Index No. (Alphabet + no.)", f: "index_no", type: "text" }, NAME_COND, { t: "Entry Date", f: "opened_on", type: "date" }],
  fields: [
    { k: "index_no", t: "Index No. (Alphabet + no.)", req: true, edit: false },
    { ...EMP_FIELD, edit: false },
    { k: "father_name_en", t: "Father's Name", auto: { from: "employee_id", path: "name.father_name_en" } },
    { k: "mother_name_en", t: "Mother's / Spouse's Name", auto: { from: "employee_id", path: "name.mother_name_en" } },
    DESIG_AUTO,
    { k: "date_of_birth", t: "Date of Birth", type: "date", auto: { from: "employee_id", path: "date_of_birth" } },
    { k: "joining_date", t: "Date of Joining", type: "date", auto: { from: "employee_id", path: "joining_date" } },
    { k: "first_posting_office_id", t: "Place of First Posting", type: "lookup", lookup: "offices", disp: "first_posting_office_name_en", edit: false },
    { k: "home_district_name_en", t: "Home District", auto: { from: "employee_id", path: "home_district_name_en" } },
    { k: "opened_on", t: "Entry Date", type: "date", edit: false },
    { k: "remarks", t: "Comments", type: "area" },
  ],
  status: noStatus,
  editable: st("active"),
  emp: ["employee"],
};

const PERIODS: [string, string][] = [["JD", "Jul to Dec"], ["JJ", "Jan to Jun"]];

export const PF_CHART: RegisterDef = {
  key: "pf.chart",
  title: "Employee PF Chart",
  sub: "",
  url: REG("pf.chart"),
  resource: "provident_fund",
  cols: [text("index_no", "Index No.", "index_no"), EMP_NAME, text("designation_short_name", "Designation"), money("basic_poisha", "Basic Pay"), x100("rate_bps", "PF Contribution %"), money("current_poisha", "Current Contribution")],
  conds: [{ t: "Index No.", f: "index_no", type: "text" }, NAME_COND, { t: "Branch / Office", f: "office", type: "uuid", lookup: "offices" }],
  fields: [
    { ...PF_ACCOUNT, t: "Index No." },
    { k: "employee_name_en", t: "Employee Name", auto: { from: "account_id", path: "employee_name_en", url: (id) => `${REG("pf.idx")}/${id}` } },
    { k: "designation_short_name", t: "Designation", auto: { from: "account_id", path: "designation_short_name", url: (id) => `${REG("pf.idx")}/${id}` } },
    { k: "basic_poisha", t: "Basic Pay", type: "money", req: true },
    { k: "rate_bps", t: "PF Contribution %", type: "x100", req: true, min: 5, max: 25 },
    { k: "current_poisha", t: "Current Contribution", type: "money" },
    { k: "arrear_poisha", t: "Arrear Contribution", type: "money" },
    { k: "total_poisha", t: "Total Amount (Current + Arrear)", type: "money", show: true },
    { k: "advance_poisha", t: "Advance against PF", type: "money" },
    { k: "advance_recovery_poisha", t: "Recovery from Advance", type: "money" },
    { k: "grand_total_poisha", t: "Grand Total", type: "money", show: true },
    { k: "period", t: "Period", type: "select", opts: PERIODS, req: true, edit: false },
    { k: "comments", t: "Comments", type: "area" },
  ],
  editable: st("draft", "returned"),
  actions: [
    act("Submit", "submit", "edit", st("draft", "returned"), { pri: true }),
    act("Post to ledger", "post", "approve", st("submitted"), { pri: true }),
    act("Return", "return", "approve", st("submitted"), { ask: [{ k: "return_note", t: "Why returned", type: "area", req: true }], bad: true }),
  ],
  emp: ["employee"],
};

const isAdvance = (r: Record<string, unknown>) => String(r.entry_kind ?? "").includes("advance") && r.entry_side === "debit";
const isContribution = (r: Record<string, unknown>) => /contribution|arrear/.test(String(r.entry_kind ?? "")) && r.entry_side === "credit";

// Read only: the ledger is written by chart posting, advances, interest runs and settlements.
export const PF_LEDGER: RegisterDef = {
  key: "pf.ledger",
  title: "PF Ledger",
  sub: "",
  url: REG("pf.ledger"),
  resource: "provident_fund",
  noCreate: true,
  cols: [
    text("index_no", "Index No.", "index_no"),
    EMP_NAME,
    { t: "Period", k: "half_key", fmt: (r) => (String(r.half_key ?? "").endsWith("JD") ? "Jul to Dec " : "Jan to Jun ") + String(r.half_key ?? "").slice(0, 4) },
    text("office_name", "Branch / Office"),
    { t: "Advance Amount", k: "debit_poisha", kind: "money", fmt: (r) => (isAdvance(r) ? moneyPoisha(Number(r.debit_poisha)) : "") },
    { t: "Contribution Amount", k: "credit_poisha", kind: "money", fmt: (r) => (isContribution(r) ? moneyPoisha(Number(r.credit_poisha)) : "") },
  ],
  conds: [{ t: "Index No.", f: "index_no", type: "text" }, NAME_COND, { t: "Branch / Office", f: "office", type: "uuid", lookup: "offices" }],
  fields: [
    { k: "index_no", t: "Index No." },
    { k: "employee_name_en", t: "Employee Name" },
    { k: "half_key", t: "Period" },
    { k: "office_name", t: "Branch / Office" },
    { k: "debit_poisha", t: "Advance Amount", type: "money" },
    { k: "credit_poisha", t: "Contribution Amount", type: "money" },
    { k: "interest_rate", t: "Interest Rate (%)" },
    { k: "running_balance_poisha", t: "Final Balance", type: "money" },
    { k: "lien_mark", t: "Lien Mark" },
    { k: "remarks", t: "Comments", type: "area" },
  ],
  status: noStatus,
  links: [
    { label: "Lien marks", key: "pf.lien" },
    { label: "Interest runs", key: "pf.int" },
  ],
  emp: ["employee"],
};

// Read only: worked out from the ledger (folio, half-year).
export const PF_BALANCING: RegisterDef = {
  key: "pf.bal",
  title: "PF Balancing Register",
  sub: "",
  url: REG("pf.bal"),
  resource: "provident_fund",
  noCreate: true,
  cols: [text("folio_no", "Folio No."), text("index_no", "Index No.", "index_no"), money("previous_balance_poisha", "Previous Balance"), money("contribution_poisha", "Contribution"), money("advance_poisha", "PF Advance"), money("debit_poisha", "Debit")],
  conds: [{ t: "Index No.", f: "index_no", type: "text" }, { t: "Branch / Office", f: "office", type: "uuid", lookup: "offices" }, { t: "Alphabet", f: "alphabet", type: "text" }],
  fields: [
    { k: "folio_no", t: "Folio No." },
    { k: "index_no", t: "Index No." },
    { k: "previous_balance_poisha", t: "Previous Balance", type: "money" },
    { k: "contribution_poisha", t: "Contribution", type: "money" },
    { k: "advance_poisha", t: "PF Advance", type: "money" },
    { k: "debit_poisha", t: "Debit", type: "money" },
    { k: "credit_poisha", t: "Credit", type: "money" },
    { k: "final_balance_poisha", t: "Final Balance", type: "money" },
    { k: "interest_poisha", t: "Interest", type: "money" },
  ],
  status: noStatus,
};

const ADVANCE_TYPES: [string, string][] = [
  ["refundable", "Refundable (3 months basic or 50% of balance)"],
  ["refundable_medical_house", "Refundable – medical or house repair (80%)"],
  ["non_refundable", "Non-refundable (80% of PF balance)"],
];
const ACCOUNT_AUTO = (k: string, t: string, path: string, type?: FieldDef["type"]): FieldDef => ({ k, t, type, auto: { from: "account_id", path, url: (id) => `${REG("pf.idx")}/${id}` } });

export const PF_ADVANCE: RegisterDef = {
  key: "adv.adv",
  title: "PF Advance Application",
  sub: "",
  url: REG("adv.adv"),
  resource: "provident_fund",
  cols: [text("index_no", "Index No.", "index_no"), EMP_NAME, { t: "Advance Type", k: "advance_kind", fmt: (r) => ADVANCE_TYPES.find(([v]) => v === r.advance_kind)?.[1] ?? "" }, money("pf_balance_poisha", "PF Balance"), money("requested_poisha", "Requested Amount"), money("approved_poisha", "Approved Amount")],
  conds: [{ t: "Index No.", f: "index_no", type: "text" }, NAME_COND, { t: "Advance Type", f: "kind", type: "text", opts: ADVANCE_TYPES }],
  fields: [
    PF_ACCOUNT,
    ACCOUNT_AUTO("employee_name_en", "Employee Name", "employee_name_en"),
    { k: "advance_kind", t: "Advance Type", type: "select", req: true, opts: ADVANCE_TYPES },
    { k: "pf_balance_poisha", t: "PF Balance", type: "money", show: true },
    { k: "requested_poisha", t: "Requested Amount", type: "money", req: true },
    { k: "approved_poisha", t: "Approved Amount", type: "money", show: true },
    { k: "purpose", t: "Comments", type: "area" },
  ],
  editable: st("draft"),
  actions: [
    act("Approve", "approve", "approve", st("draft"), { ask: [{ k: "approved_poisha", t: "Approved Amount", type: "money", req: true }, { k: "installments", t: "Installments", type: "number" }], pri: true }),
    act("Disburse", "disburse", "approve", st("approved"), { ask: [{ k: "disbursed_on", t: "Disbursed on", type: "date", req: true }] }),
    act("Reject", "reject", "approve", st("draft"), { ask: [ASK_REJECT], bad: true }),
    act("Cancel", "cancel", "edit", st("draft", "approved"), { bad: true }),
  ],
  emp: ["employee"],
};

export const PF_GRANT: RegisterDef = {
  key: "grant.g",
  title: "Final PF Grant",
  sub: "",
  url: REG("grant.g"),
  resource: "provident_fund",
  cols: [text("index_no", "Index No.", "index_no"), EMP_NAME, money("net_payable_poisha", "Final PF Balance"), date("settlement_date", "Grant Date", "date"), text("paying_office_name_en", "Paying Branch")],
  conds: [{ t: "Index No.", f: "index_no", type: "text" }, NAME_COND, { t: "Grant Date", f: "date", type: "date" }],
  fields: [
    PF_ACCOUNT,
    { k: "employee_name_en", t: "Employee Name", auto: { from: "account_id", path: "employee_name_en", url: (id) => `${REG("pf.idx")}/${id}` } },
    { k: "net_payable_poisha", t: "Final PF Balance", type: "money", show: true },
    { k: "settlement_date", t: "Grant Date", type: "date", edit: false },
    { k: "paying_office_id", t: "Paying Branch", type: "lookup", lookup: "offices", disp: "paying_office_name_en", edit: false },
    { k: "comments", t: "Comments", type: "area", edit: false },
  ],
  editable: never,
  actions: [
    act("Approve", "approve", "approve", st("draft"), { pri: true }),
    act("Paid", "pay", "approve", st("approved"), { ask: ASK_PAID }),
    act("Cancel", "cancel", "edit", st("draft"), { bad: true }),
  ],
  emp: ["employee"],
};

// --- Loans ------------------------------------------------------------------------------------

// Design: House Building / Motorcycle / Computer / Others (the loan types master).
export const LOAN_APPLICATION: RegisterDef = {
  key: "loan.app",
  title: "Application",
  sub: "",
  url: REG("loan.app"),
  resource: "loans",
  cols: [EMP_NAME, text("loan_type_name_en", "Loan Type"), text("designation_short_name", "Designation"), text("office_name_en", "Branch / Office"), date("confirmation_date", "Date of Confirmation"), money("basic_poisha", "Basic Pay")],
  conds: [NAME_COND, { t: "Loan Type", f: "type", type: "uuid", lookup: "loan_types" }],
  fields: [
    EMP_FIELD,
    { k: "loan_type_id", t: "Loan Type", type: "lookup", lookup: "loan_types", disp: "loan_type_name_en", req: true, edit: false },
    DESIG_AUTO,
    { k: "office_name_en", t: "Branch / Office", auto: { from: "employee_id", path: "posting.office_name_en" } },
    { k: "date_of_birth", t: "Date of Birth", type: "date", auto: { from: "employee_id", path: "date_of_birth" } },
    { k: "confirmation_date", t: "Date of Confirmation", type: "date", edit: false },
    { k: "retirement_date", t: "Date of Retirement", type: "date", auto: { from: "employee_id", path: "retirement_date" } },
    { k: "basic_poisha", t: "Basic Pay", type: "money", show: true },
    { k: "ceiling_poisha", t: "Ceiling", type: "money", show: true },
    { k: "requested_amount_poisha", t: "Requested Amount", type: "money", req: true },
    { k: "others_text", t: "Others", type: "area" },
  ],
  editable: st("submitted"),
  links: [{ label: "Sanction Letter", key: "loan.san" }],
  actions: [
    act("Reject", "reject", "approve", st("submitted"), { ask: [ASK_REJECT], bad: true }),
    act("Withdraw", "withdraw", "edit", st("submitted"), { bad: true }),
  ],
  emp: ["employee"],
};

export const LOAN_SANCTION: RegisterDef = {
  key: "loan.san",
  title: "Sanction Letter",
  sub: "",
  url: REG("loan.san"),
  resource: "loans",
  cols: [EMP_NAME, text("loan_type_name_en", "Loan Type"), date("sanction_date", "Sanction Date", "sanction_date"), money("sanctioned_amount_poisha", "Amount"), text("installments", "Installments"), { t: "Interest Rate (%)", k: "interest_bps", kind: "num", fmt: (r) => (r.interest_bps == null ? "" : (Number(r.interest_bps) / 100).toFixed(2)) }],
  conds: [NAME_COND, { t: "Loan Type", f: "type", type: "uuid", lookup: "loan_types" }, { t: "Sanction Date", f: "sanction_date", type: "date" }],
  fields: [
    EMP_FIELD,
    { k: "loan_type_id", t: "Loan Type", type: "lookup", lookup: "loan_types", disp: "loan_type_name_en", edit: false },
    { k: "sanction_date", t: "Sanction Date", type: "date", req: true },
    { k: "sanctioned_amount_poisha", t: "Amount", type: "money", req: true },
    { k: "installments", t: "Installments", type: "number" },
    { k: "interest_bps", t: "Interest Rate (%)", type: "x100" },
    { k: "others_text", t: "Comments", type: "area" },
  ],
  editable: st("draft"),
  links: [{ label: "Loan Accounting", key: "loan.led" }],
  actions: [
    act("Sanction", "sanction", "approve", st("draft"), { pri: true }),
    act("Disburse", "disburse", "approve", st("sanctioned"), { ask: [{ k: "disbursed_on", t: "Disbursed on", type: "date", req: true }] }),
    act("Cancel", "cancel", "edit", st("draft", "sanctioned"), { bad: true }),
  ],
  emp: ["employee"],
};

// + New records a repayment of the employee's disbursed loan (the credit); interest and
// disbursement rows are written by the system.
export const LOAN_LEDGER: RegisterDef = {
  key: "loan.led",
  title: "Loan Accounting",
  sub: "",
  url: REG("loan.led"),
  resource: "loans",
  cols: [EMP_NAME, date("entry_date", "Date", "date"), text("details", "Details"), text("rate_text", "Interest Rate (%)"), money("debit_poisha", "Debit"), money("credit_poisha", "Credit")],
  conds: [NAME_COND, { t: "Date", f: "date", type: "date" }],
  fields: [
    EMP_FIELD,
    { k: "entry_date", t: "Date", type: "date", req: true, edit: false },
    { k: "details", t: "Details", show: true },
    { k: "rate_text", t: "Interest Rate (%)", show: true },
    { k: "debit_poisha", t: "Debit", type: "money", show: true },
    { k: "amount_poisha", t: "Credit", type: "money", req: true, edit: false, disp: "credit_poisha" },
    { k: "balance_poisha", t: "Balance", type: "money", show: true },
    { k: "reference", t: "Remarks", type: "area", edit: false },
  ],
  status: noStatus,
  editable: never,
  emp: ["employee"],
};

// --- Superannuation ----------------------------------------------------------------------------

export const PRL: RegisterDef = {
  key: "sup.prl",
  title: "PRL Sanction",
  sub: "",
  url: REG("sup.prl"),
  resource: "superannuation",
  cols: [text("despatch_no", "Despatch No."), date("despatch_date", "Despatch Date", "despatch_date"), EMP_NAME, text("father_name_en", "Father's Name"), text("last_designation_short_name", "Last Designation"), text("last_office_name_en", "Last Posting")],
  conds: [{ t: "Despatch No.", f: "despatch_no", type: "text" }, NAME_COND, { t: "Despatch Date", f: "despatch_date", type: "date" }],
  fields: [
    { k: "despatch_no", t: "Despatch No.", req: true },
    { k: "despatch_date", t: "Despatch Date", type: "date" },
    EMP_FIELD,
    { k: "father_name_en", t: "Father's Name", auto: { from: "employee_id", path: "name.father_name_en" } },
    { k: "last_designation_id", t: "Last Designation", type: "lookup", lookup: "designations", disp: "last_designation_short_name" },
    { k: "last_office_id", t: "Last Posting", type: "lookup", lookup: "offices", disp: "last_office_name_en" },
    { k: "prl_period", t: "PRL Period", show: true },
  ],
  // Separations (retirement, resignation, termination) come before a PRL / gratuity case.
  links: [{ label: "Separations", key: "sup.sep" }],
  actions: [act("Issue", "approve", "approve", st("draft"), { pri: true }), act("Cancel", "cancel", "edit", st("draft"), { bad: true })],
  emp: ["employee"],
};

const SEP_KINDS = opts(["resigned", "retired", "self_retired", "terminated", "force_terminated", "dismissed", "removed", "deceased"]);

export const SEPARATIONS: RegisterDef = {
  key: "sup.sep",
  title: "Separations",
  sub: "Retirement, resignation, termination and death orders. An issued separation is needed before a gratuity / pension case.",
  url: REG("sup.sep"),
  resource: "service_events",
  cols: [text("order_no", "Order No."), date("order_date", "Order date"), ...EMP_COLS, coded("separation_kind", "Separation"), date("effective_date", "Effective date", "effective_date")],
  conds: [...EMP_CONDS, { t: "Status", f: "status", type: "text", opts: opts(["draft", "issued", "cancelled"]) }, { t: "Separation", f: "kind", type: "text", opts: SEP_KINDS }],
  fields: [
    { k: "order_no", t: "Order No.", help: NEXT_NO, edit: false },
    { k: "order_date", t: "Order date", type: "date", req: true },
    EMP_FIELD,
    ...EMP_VIEW,
    { k: "separation_kind", t: "Separation", type: "select", opts: SEP_KINDS, req: true, edit: false },
    { k: "effective_date", t: "Effective date", type: "date", req: true },
    { k: "date_of_death", t: "Date of death (if deceased)", type: "date" },
    { k: "reason", t: "Reason", type: "area" },
    { k: "comments", t: "Comments", type: "area" },
    ro("cancel_reason", "Cancel reason"),
  ],
  actions: [
    act("Issue", "issue", "approve", st("draft"), { pri: true }),
    act("Cancel", "cancel", "edit", st("draft"), { ask: [{ k: "cancel_reason", t: "Reason", type: "area", req: true }], bad: true }),
  ],
  emp: ["employee"],
};

export const LEAVE_ENCASHMENT: RegisterDef = {
  key: "sup.enc",
  title: "Leave Encashment",
  sub: "",
  url: REG("sup.enc"),
  resource: "superannuation",
  cols: [text("despatch_no", "Despatch No."), EMP_NAME, text("designation_short_name", "Last Designation"), money("basic_poisha", "Basic Pay"), text("months_due", "Months Due for Encashment"), money("amount_poisha", "Amount")],
  conds: [NAME_COND],
  fields: [
    { k: "despatch_no", t: "Despatch No.", req: true },
    { ...EMP_FIELD },
    DESIG_AUTO_LAST,
    { k: "basic_poisha", t: "Basic Pay", type: "money", show: true },
    { k: "months_due", t: "Months Due for Encashment", type: "number", show: true },
    { k: "amount_poisha", t: "Amount", type: "money", show: true },
  ],
  editable: st("draft", "approved"),
  actions: [
    act("Approve", "approve", "approve", st("draft"), { pri: true }),
    act("Paid", "pay", "approve", st("approved"), { ask: ASK_PAID }),
    act("Cancel", "cancel", "create", st("draft"), { bad: true }),
  ],
  emp: ["employee"],
};


const RET_ACTIONS = [
  act("Recalculate", "recalculate", "edit", st("draft")),
  act("Approve", "approve", "approve", st("draft"), { pri: true }),
  act("Gratuity paid", "gratuity_paid", "approve", st("approved"), { ask: [{ k: "gratuity_paid_on", t: "Paid on", type: "date", req: true }, { k: "gratuity_payment_ref", t: "Payment reference" }] }),
  act("Cancel", "cancel", "edit", st("draft"), { bad: true }),
];

export const GRATUITY: RegisterDef = {
  key: "sup.grat",
  title: "Gratuity",
  sub: "",
  url: REG("sup.grat"),
  resource: "superannuation",
  cols: [text("gratuity_despatch_no", "Despatch No."), EMP_NAME, text("designation_short_name", "Last Designation"), money("gratuity_gross_poisha", "Total Gratuity Amount"), money("gratuity_deductions_poisha", "Total Deduction"), money("gratuity_net_poisha", "Net Pay")],
  conds: [NAME_COND],
  fields: [
    { k: "despatch_no", t: "Despatch No.", req: true, disp: "gratuity_despatch_no", edit: false },
    EMP_FIELD,
    DESIG_AUTO_LAST,
    { k: "gratuity_gross_poisha", t: "Total Gratuity Amount", type: "money", show: true },
    { k: "gratuity_deductions_poisha", t: "Total Deduction", type: "money", show: true },
    { k: "gratuity_net_poisha", t: "Net Pay", type: "money", show: true },
    { k: "paying_office_id", t: "Paying Branch", type: "lookup", lookup: "offices", disp: "paying_office_name_en" },
  ],
  editable: st("draft", "approved"),
  links: [{ label: "Separations", key: "sup.sep" }],
  actions: RET_ACTIONS,
  emp: ["employee"],
};

export const PENSION: RegisterDef = {
  ...GRATUITY,
  key: "sup.pen",
  title: "Pension",
  url: REG("sup.pen"),
  cols: [text("pension_despatch_no", "Despatch No."), EMP_NAME, { t: "Pension Type", k: "pension_kind", fmt: (r) => (r.pension_kind === "family" ? "Family Pension" : r.pension_kind ? "Self Pension" : "") }, money("monthly_pension_poisha", "Pension Amount"), money("medical_allowance_poisha", "Medical Allowance"), date("pension_effective_from", "Effective Date")],
  fields: [
    { k: "despatch_no", t: "Despatch No.", req: true, disp: "pension_despatch_no", edit: false },
    EMP_FIELD,
    { k: "pension_kind", t: "Pension Type", type: "select", opts: [["self", "Self Pension"], ["family", "Family Pension"]], edit: false },
    { k: "monthly_pension_poisha", t: "Pension Amount", type: "money", show: true },
    { k: "medical_allowance_poisha", t: "Medical Allowance", type: "money", show: true },
    { k: "pension_effective_from", t: "Effective Date", type: "date", show: true },
    { k: "paying_office_id", t: "Paying Branch", type: "lookup", lookup: "offices", disp: "paying_office_name_en" },
  ],
};

// Read only: bonuses and LFA are paid through bonus pay runs (Payroll).
export const BONUS_LFA: RegisterDef = {
  key: "sup.bon",
  title: "Bonus and LFA",
  sub: "",
  url: REG("sup.bon"),
  resource: "superannuation",
  noCreate: true,
  cols: [text("name_en", "Employee Name", "employee_name"), text("bonus_name_en", "Bonus Type"), text("fiscal_year", "Year", "year"), money("amount_poisha", "Amount")],
  conds: [NAME_COND, { t: "Year", f: "year", type: "int" }],
  fields: [{ k: "name_en", t: "Employee Name" }, { k: "bonus_name_en", t: "Bonus Type" }, { k: "fiscal_year", t: "Year" }, { k: "amount_poisha", t: "Amount", type: "money" }],
  status: noStatus,
};

// --- Welfare --------------------------------------------------------------------------------


const WELFARE_ACTIONS = [
  act("Approve", "approve", "approve", st("submitted"), { pri: true }),
  act("Reject", "reject", "approve", st("submitted"), { ask: [ASK_REJECT], bad: true }),
  act("Paid", "pay", "approve", st("approved"), { ask: ASK_PAID }),
  act("Close", "close", "approve", st("paid", "approved")),
  act("Withdraw", "withdraw", "edit", st("submitted"), { bad: true }),
];

// Level (PSC / JSC / SSC / HSC / Other) and the donation types are the welfare schemes.
export const SCHOLARSHIP: RegisterDef = {
  key: "wel.sch",
  title: "Educational Scholarship",
  sub: "",
  url: REG("wel.sch"),
  resource: "welfare_fund",
  cols: [EMP_NAME, text("beneficiary_name", "Child Name"), text("scheme_name_en", "Level"), text("gpa", "Result"), money("amount_poisha", "Amount")],
  conds: [NAME_COND, { t: "Level", f: "scheme", type: "uuid", lookup: "welfare_schemes" }],
  fields: [
    EMP_FIELD,
    { k: "beneficiary_name", t: "Child Name", req: true },
    { k: "scheme_id", t: "Level", type: "lookup", lookup: "welfare_schemes", disp: "scheme_name_en", req: true, edit: false },
    { k: "gpa_x100", t: "Result", type: "x100" },
    { k: "amount_poisha", t: "Amount", type: "money" },
    { k: "comments", t: "Comments", type: "area" },
  ],
  editable: st("submitted"),
  actions: WELFARE_ACTIONS,
  emp: ["employee"],
};

export const DONATION: RegisterDef = {
  key: "wel.don",
  title: "Donation",
  sub: "",
  url: REG("wel.don"),
  resource: "welfare_fund",
  cols: [EMP_NAME, text("scheme_name_en", "Donation Type"), money("amount_poisha", "Amount"), date("event_date", "Effective Date")],
  conds: [NAME_COND, { t: "Donation Type", f: "scheme", type: "uuid", lookup: "welfare_schemes" }],
  fields: [
    EMP_FIELD,
    { k: "scheme_id", t: "Donation Type", type: "lookup", lookup: "welfare_schemes", disp: "scheme_name_en", req: true, edit: false },
    { k: "amount_poisha", t: "Amount", type: "money", req: true },
    { k: "event_date", t: "Effective Date", type: "date" },
    { k: "comments", t: "Comments", type: "area" },
  ],
  editable: st("submitted"),
  actions: WELFARE_ACTIONS,
  emp: ["employee"],
};

// --- Pay fixation, salary, TA, tax ---------------------------------------------------------------

// Design: Initial Salary/Increment/Promotion/National Pay Scale/Selection Grade/Time Scale/
// Punishment (Lower Scale)/Punishment (Lower Grade)/Others.
const FIXATION_TYPES: [string, string][] = [
  ["initial", "Initial Salary"],
  ["annual_increment", "Increment"],
  ["promotion", "Promotion"],
  ["national_pay_scale", "National Pay Scale"],
  ["selection_grade", "Selection Grade"],
  ["time_scale", "Time Scale"],
  ["punishment_reduction", "Punishment (Lower Scale)"],
  ["punishment_reduction_grade", "Punishment (Lower Grade)"],
  ["other", "Others"],
];
// Both punishment options are stored as a reduction linked to the punishment order.
const FIXATION_SEND = { punishment_reduction_grade: "punishment_reduction" };

export const PAY_FIXATION: RegisterDef = {
  key: "fix.fix",
  title: "Pay Fixation",
  sub: "",
  url: REG("fix.fix"),
  resource: "pay_fixation",
  cols: [text("employee_name_en", "Employee Name", "employee_name"), { t: "Fixation Type", k: "fixation_kind", fmt: (r) => FIXATION_TYPES.find(([v]) => v === r.fixation_kind)?.[1] ?? capText(r.fixation_kind) }, date("effective_from", "Effective Date", "effective_from"), money("old_basic_poisha", "Old Basic Pay"), money("basic_poisha", "New Basic Pay")],
  conds: [{ t: "Employee Name", f: "employee_name", type: "text" }, { t: "Fixation Type", f: "kind", type: "text", opts: FIXATION_TYPES.filter(([v]) => v !== "punishment_reduction_grade") }, { t: "Effective Date", f: "effective_from", type: "date" }],
  fields: [
    EMP_FIELD,
    { k: "fixation_kind", t: "Fixation Type", type: "select", req: true, edit: false, opts: FIXATION_TYPES, sendAs: FIXATION_SEND },
    { k: "effective_from", t: "Effective Date", type: "date", req: true },
    {
      k: "old_basic_poisha",
      t: "Old Basic Pay",
      type: "money",
      auto: { from: "employee_id", path: "items.0.basic_poisha", url: (id) => `${REG("fix.fix")}?f.employee.eq=${id}&f.status.eq=issued&sort=-effective_from&page_size=1` },
    },
    { k: "basic_poisha", t: "New Basic Pay", type: "money", req: true },
    { k: "remarks", t: "Comments", type: "area" },
  ],
  actions: [act("Issue", "issue", "approve", st("draft"), { pri: true }), act("Cancel", "cancel", "edit", st("draft"), { bad: true })],
  emp: ["employee"],
};

// Read only: from the pay runs (Payroll).
export const SALARY_STATEMENT: RegisterDef = {
  key: "sal.st",
  title: "Salary Statement",
  sub: "",
  url: REG("sal.st"),
  resource: "salary_allowances",
  noCreate: true,
  cols: [text("name_en", "Employee Name", "employee_name"), text("designation", "Designation"), text("office_name", "Branch / Office"), text("account", "Savings A/C No.")],
  conds: [NAME_COND, { t: "Branch / Office", f: "office", type: "uuid", lookup: "offices" }],
  fields: [{ k: "name_en", t: "Employee Name" }, { k: "designation", t: "Designation" }, { k: "office_name", t: "Branch / Office" }, { k: "account", t: "Savings A/C No." }, { k: "comments", t: "Comments", type: "area" }],
  status: noStatus,
};

// Read only: from the pay runs (Payroll).
export const LUNCH_SUBSIDY: RegisterDef = {
  key: "sal.lunch",
  title: "Lunch Subsidy",
  sub: "",
  url: REG("sal.lunch"),
  resource: "salary_allowances",
  noCreate: true,
  cols: [text("name_en", "Employee Name", "employee_name"), text("period_key", "Month", "period"), text("working_days", "Working Days"), text("attended_days", "Attendance Days"), money("amount_poisha", "Amount in Tk")],
  conds: [NAME_COND, { t: "Month", f: "period", type: "text" }],
  fields: [{ k: "name_en", t: "Employee Name" }, { k: "period_key", t: "Month" }, { k: "working_days", t: "Working Days" }, { k: "attended_days", t: "Attendance Days" }, { k: "amount_poisha", t: "Amount in Tk", type: "money" }],
  status: noStatus,
};

export const TA_BILL: RegisterDef = {
  key: "sal.ta",
  title: "T.A. Bill",
  sub: "",
  url: REG("sal.ta"),
  resource: "salary_allowances",
  cols: [EMP_NAME, text("office_name_en", "Branch / Office"), money("amount_claimed_poisha", "Amount Claimed"), money("amount_approved_poisha", "Amount Approved")],
  conds: [NAME_COND, { t: "Branch / Office", f: "office", type: "uuid", lookup: "offices" }],
  fields: [
    EMP_FIELD,
    { k: "office_name_en", t: "Branch / Office", auto: { from: "employee_id", path: "posting.office_name_en" } },
    { k: "amount_claimed_poisha", t: "Amount Claimed", type: "money", req: true, edit: false },
    { k: "amount_approved_poisha", t: "Amount Approved", type: "money", show: true },
    { k: "comments", t: "Comments", type: "area" },
  ],
  actions: [
    act("Submit", "submit", "edit", st("draft"), { pri: true }),
    act("Check", "check", "edit", st("submitted")),
    act("Approve", "approve", "approve", st("checked"), { ask: [{ k: "amount_approved_poisha", t: "Amount Approved", type: "money" }], pri: true }),
    act("Reject", "reject", "approve", st("submitted", "checked"), { ask: [ASK_REJECT], bad: true }),
    act("Withdraw", "withdraw", "edit", st("draft", "submitted"), { bad: true }),
  ],
  emp: ["employee"],
};

// Read only: from the tax computation of the income year.
export const TAX_BROAD_SHEET: RegisterDef = {
  key: "tax.broad",
  title: "Broad Sheet",
  sub: "",
  url: REG("tax.broad"),
  resource: "income_tax",
  noCreate: true,
  cols: [text("name_en", "Employee Name", "employee_name"), text("fiscal_year_label", "Income Year", "year"), money("total_taxable_poisha", "Taxable Income"), money("projected_net_tax_poisha", "Tax Amount"), money("total_tax_deducted_poisha", "Deducted so far")],
  conds: [NAME_COND, { t: "Income Year", f: "year", type: "int" }],
  fields: [{ k: "name_en", t: "Employee Name" }, { k: "fiscal_year_label", t: "Income Year" }, { k: "total_taxable_poisha", t: "Taxable Income", type: "money" }, { k: "projected_net_tax_poisha", t: "Tax Amount", type: "money" }, { k: "total_tax_deducted_poisha", t: "Deducted so far", type: "money" }, { k: "comments", t: "Comments", type: "area" }],
  status: noStatus,
};

// --- Complaint / audit / disciplinary ----------------------------------------------------------------

const RAISED_BY: [string, string][] = [["hrd", "HRD"], ["icc", "ICC Department"], ["mvc", "MVC"], ["lad_1", "LAD-1"], ["gm_office", "GM Office"], ["div_audit_office", "Divisional Audit Office"], ["zm_office", "ZM Office"], ["za_office", "ZA Office"], ["branch", "Branch"], ["other", "Others"]];
const PARTS: [string, string][] = [["part_1", "1st part - charge sheet"], ["part_2", "2nd part - show cause"], ["part_3", "3rd part - no objection"]];
const OBS_STATUS = opts(["open", "classified", "show_cause_issued", "reply_received", "charge_sheet_proposed", "sent_to_hrd", "settled", "closed_no_objection", "dropped"]);
const openObs = (r: Record<string, unknown>) => !["settled", "closed_no_objection", "dropped"].includes(String(r.status));
const NOTE: FieldDef = { k: "settlement_note", t: "Note", type: "area", req: true };

const DESIGN_STATUS: [string, string][] = [["Open", "Open"], ["Reply received", "Reply received"], ["Settled", "Settled"]];
const BRANCH = (t: string, disp: string): FieldDef => ({ k: "concerned_office_id", t, type: "lookup", lookup: "offices", disp, req: true, edit: false });
const BB_HELP = "Worked out from the Bangladesh Bank audit paras of the month when left empty.";

export const OBSERVATIONS: RegisterDef = {
  key: "comp.comp",
  title: "Audit Observation Register",
  sub: "",
  url: REG("comp.comp"),
  resource: "audit_observations",
  cols: [{ t: "Source", k: "raised_by_kind", fmt: (r) => RAISED_BY.find(([v]) => v === r.raised_by_kind)?.[1] ?? "" }, text("concerned_office_name_en", "Branch / Office"), text("employee_name_en", "Employee Name", "employee_name"), { t: "Classification", k: "classification", fmt: (r) => PARTS.find(([v]) => v === r.classification)?.[1] ?? "" }, date("date_received", "Date Received", "received"), text("description", "Description of Irregularities")],
  conds: [{ t: "Source", f: "raised_by", type: "text", opts: RAISED_BY }, { t: "Branch / Office", f: "office", type: "uuid", lookup: "offices" }, NAME_COND, { t: "Classification", f: "part", type: "text", opts: PARTS }, { t: "Date Received", f: "received", type: "date" }],
  fields: [
    { k: "raised_by_kind", t: "Source", type: "select", opts: RAISED_BY, req: true, edit: false },
    { k: "concerned_office_id", t: "Branch / Office", type: "lookup", lookup: "offices", disp: "concerned_office_name_en", edit: false },
    { ...EMP_FIELD, req: false, edit: false },
    { k: "proposed_part", t: "Classification", type: "select", opts: PARTS, req: true, edit: false },
    { k: "received_on", t: "Date Received", type: "date" },
    { k: "description", t: "Description of Irregularities", type: "area", req: true },
    { k: "design_status", t: "Status", type: "select", opts: DESIGN_STATUS, show: true },
    { k: "comments", t: "Comments", type: "area" },
  ],
  status: (r) => String(r.design_status ?? ""),
  editable: openObs,
  viewExtra: (r) => (
    <Children
      parent={String(r.id)}
      def={{
        key: "comp.comp.persons",
        title: "Employees on this observation",
        resource: "audit_observations",
        parentField: "observation_id",
        cols: [...EMP_COLS, coded("person_role", "Role"), money("liability_amount_poisha", "Liability"), money("liability_recovered_poisha", "Recovered")],
        fields: [
          { ...EMP_FIELD, t: "Employee" },
          { k: "person_role", t: "Role", type: "select", opts: opts(["responsible", "concerned", "witness"]), req: true },
          { k: "liability_amount_poisha", t: "Liability amount", type: "money" },
          { k: "liability_recovered_poisha", t: "Recovered", type: "money" },
          { k: "remarks", t: "Remarks", type: "area" },
        ],
      }}
    />
  ),
  links: [
    { label: "Show causes", key: "disc.sc" },
    { label: "Charge sheets", key: "disc.cs" },
  ],
  actions: [
    act("Classify", "classify", "approve", st("open"), { ask: [{ k: "icc_part", t: "Classification", type: "select", opts: PARTS, help: "Leave empty to confirm the proposed classification." }], pri: true }),
    act("Send to HRD", "send_hrd", "edit", st("classified", "reply_received"), { ask: [{ k: "sent_to_hrd_on", t: "Date sent to HRD", type: "date", req: true }] }),
    act("Settle", "settle", "approve", openObs, { ask: [{ k: "settled_on", t: "Settled on", type: "date", req: true }, NOTE] }),
    act("No objection", "no_objection", "approve", openObs, { ask: [NOTE] }),
    act("Drop", "drop", "approve", openObs, { ask: [NOTE], bad: true }),
    act("Propose charge sheet", "charge_sheet", "edit", (r) => r.icc_part === "part_1" && openObs(r), {
      ask: [
        { k: "employee_id", t: "Charged employee", type: "employee", req: true },
        { k: "allegations", t: "Allegations", type: "area", req: true },
      ],
    }),
  ],
  emp: ["employee"],
};

const AUDIT_KINDS: [string, string][] = [["internal", "Internal audit"], ["special", "Special audit"], ["bangladesh_bank", "Bangladesh Bank"], ["commercial", "Commercial audit"], ["icc_inspection", "ICC inspection"], ["other", "Other"]];

export const AUDITS: RegisterDef = {
  key: "comp.audits",
  title: "Audit Reports",
  sub: "Audit reports received (any kind); their paras are entered in the Audit Observation Register.",
  url: REG("comp.audits"),
  resource: "audit_observations",
  cols: [text("audit_no", "Audit No."), { t: "Type of Audit", k: "audit_kind", fmt: (r) => AUDIT_KINDS.find(([v]) => v === r.audit_kind)?.[1] ?? "" }, text("office_name_en", "Branch / Office"), date("period_from", "Period from"), date("period_to", "Period to"), date("report_received_on", "Date Report Received", "received")],
  conds: [{ t: "Type of Audit", f: "kind", type: "text", opts: AUDIT_KINDS }, { t: "Office", f: "office", type: "uuid", lookup: "offices" }, { t: "Status", f: "status", type: "text", opts: opts(["open", "closed"]) }],
  fields: [
    { k: "audit_no", t: "Audit No.", req: true, edit: false },
    { k: "audit_kind", t: "Type of Audit", type: "select", opts: AUDIT_KINDS, req: true, edit: false },
    { k: "audited_office_id", t: "Branch / Office", type: "lookup", lookup: "offices", disp: "office_name_en", req: true, edit: false },
    { k: "auditor_office_id", t: "Auditing office", type: "lookup", lookup: "offices", edit: false },
    { k: "auditor_text", t: "Auditor (team or person)", help: "Required when no auditing office is chosen." },
    { k: "period_from", t: "Period from", type: "date", req: true },
    { k: "period_to", t: "Period to", type: "date", req: true },
    { k: "report_received_on", t: "Date Report Received", type: "date", req: true },
    { k: "fiscal_year", t: "Fiscal year (start year)", type: "number", req: true, edit: false },
    { k: "remarks", t: "Comments", type: "area" },
  ],
  editable: st("open"),
  links: [{ label: "Audit Observation Register", key: "comp.comp" }],
  actions: [act("Close", "close", "approve", st("open"))],
};

const RESPONSE_LEVELS: [string, string][] = [["branch", "Branch Answer"], ["controlling_authority", "Controlling Authority Comments"], ["head_office", "Head Office Comments"]];

export const INTERNAL_AUDIT: RegisterDef = {
  key: "disc.int",
  title: "Internal Audit Report",
  sub: "",
  url: REG("disc.int"),
  resource: "disciplinary_cases",
  cols: [text("office_name", "Branch Name"), text("duration_text", "Time Duration"), text("title", "Objection Title"), text("branch_answer", "Branch Answer"), text("controlling_authority_comment", "Controlling Authority Comments"), text("division_ho_comment", "Head Office Comments")],
  conds: [{ t: "Branch Name", f: "office", type: "uuid", lookup: "offices" }, { t: "Received", f: "received", type: "date" }],
  fields: [
    BRANCH("Branch Name", "office_name"),
    { k: "duration_text", t: "Time Duration" },
    { k: "title", t: "Objection Title", type: "area", req: true },
    { k: "branch_answer", t: "Branch Answer", type: "area", edit: false },
    { k: "controlling_authority_comment", t: "Controlling Authority Comments", type: "area", edit: false },
    { k: "division_ho_comment", t: "Head Office Comments", type: "area", edit: false },
  ],
  status: noStatus,
  editable: openObs,
  actions: [act("Add answer / comment", "respond", "edit", openObs, { ask: [{ k: "response_level", t: "Answer / comment of", type: "select", opts: RESPONSE_LEVELS, req: true }, { k: "response_text", t: "Text", type: "area", req: true }] })],
};

export const PART1: RegisterDef = {
  key: "disc.p1",
  title: "Part-1 / Special Audit Objection",
  sub: "",
  url: REG("disc.p1"),
  resource: "disciplinary_cases",
  cols: [text("branch_name", "Branch / Zone"), date("report_received_on", "Date Report Received", "received"), coded("audit_kind", "Type of Audit"), text("description", "Brief Description of Irregularities"), text("employee_name_en", "Charged Employee"), text("designation_name_en", "Designation"), date("prl_start_date", "Date of PRL"), date("sent_to_hrd_on", "Date Sent to HRD"), text("dealing_officer", "Dealing Officer")],
  conds: [{ t: "Branch / Zone", f: "branch", type: "uuid", lookup: "offices" }, { t: "Date Report Received", f: "received", type: "date" }],
  fields: [
    BRANCH("Branch / Zone", "branch_name"),
    { k: "received_on", t: "Date Report Received", type: "date" },
    { k: "audit_type_text", t: "Type of Audit" },
    { k: "description", t: "Brief Description of Irregularities", type: "area", req: true },
    { k: "charged_employee_text", t: "Charged Employee", type: "area" },
    { k: "charged_designation_id", t: "Designation", type: "lookup", lookup: "designations", disp: "designation_name_en" },
    { k: "prl_date", t: "Date of PRL", type: "date" },
    { k: "reported_to_hrd_on", t: "Date Sent to HRD", type: "date" },
    { k: "dealing_officer_text", t: "Dealing Officer" },
    { k: "comments", t: "Comments", type: "area" },
  ],
  status: noStatus,
  editable: openObs,
  links: [
    { label: "Charge sheets", key: "disc.cs" },
    { label: "Suspensions", key: "disc.susp" },
    { label: "Punishments", key: "disc.pun" },
  ],
};

export const BB_AUDIT: RegisterDef = {
  key: "disc.bb",
  title: "Bangladesh Bank Audit Report",
  sub: "",
  url: REG("disc.bb"),
  resource: "disciplinary_cases",
  cols: [text("office_name_en", "Branch Name"), { t: "Month", k: "statement_month", fmt: (r) => String(r.statement_month ?? "").slice(0, 7) }, text("unsettled_fy_start_paras", "Unsettled at FY Start (paras)"), text("received_paras", "Received This Month (paras)"), text("settled_paras", "Settled This Month (paras)"), text("unsettled_month_end_paras", "Unsettled at Month End (paras)")],
  conds: [{ t: "Branch Name", f: "office", type: "uuid", lookup: "offices" }, { t: "Month", f: "month", type: "date" }],
  fields: [
    { k: "office_id", t: "Branch Name", type: "lookup", lookup: "offices", disp: "office_name_en", req: true, edit: false },
    { k: "unsettled_fy_start_paras", t: "Unsettled at FY Start (paras)", type: "number", help: BB_HELP },
    { k: "received_paras", t: "Received This Month (paras)", type: "number", help: BB_HELP },
    { k: "settled_paras", t: "Settled This Month (paras)", type: "number", help: BB_HELP },
    { k: "unsettled_month_end_paras", t: "Unsettled at Month End (paras)", type: "number", help: BB_HELP },
    { k: "comments", t: "Comments", type: "area" },
  ],
  status: (r) => (r.is_active === false ? "Inactive" : ""),
  editable: (r) => r.is_active !== false,
  actions: [act("Delete", "deactivate", "edit", (r) => r.is_active !== false, { bad: true }), act("Restore", "activate", "edit", (r) => r.is_active === false)],
};

export const COMMERCIAL_AUDIT: RegisterDef = {
  key: "disc.ca",
  title: "Commercial Audit Report",
  sub: "",
  url: REG("disc.ca"),
  resource: "disciplinary_cases",
  cols: [text("office_name", "Branch / Office"), text("duration_text", "Period of Audit"), text("para_no", "Para No."), text("description", "Description of Irregularities"), date("compliance_date", "Date of Compliance"), date("bilateral_meeting_on", "Date of Bilateral / Trilateral Meeting")],
  conds: [{ t: "Branch / Office", f: "office", type: "uuid", lookup: "offices" }, { t: "Received", f: "received", type: "date" }],
  fields: [
    BRANCH("Branch / Office", "office_name"),
    { k: "duration_text", t: "Period of Audit" },
    { k: "para_no", t: "Para No." },
    { k: "description", t: "Description of Irregularities", type: "area", req: true },
    { k: "compliance_date", t: "Date of Compliance", type: "date" },
    { k: "bilateral_meeting_on", t: "Date of Bilateral / Trilateral Meeting", type: "date" },
    { k: "comments", t: "Comments", type: "area" },
  ],
  status: noStatus,
  editable: openObs,
};

export const RETIRED_LIABILITIES: RegisterDef = {
  key: "disc.ret",
  title: "Retired Employees Liabilities",
  sub: "",
  url: REG("disc.ret"),
  resource: "disciplinary_cases",
  cols: [text("office_name", "Branch Name"), { t: "Type of Audit", k: "audit_kind", fmt: (r) => (r.source === "loan" ? "Loan" : capText(r.audit_kind)) }, text("para_no", "Para No."), text("title", "Title of Objection"), money("liability_poisha", "Related Amount"), text("employee_name_en", "Employee", "employee_name")],
  conds: [{ t: "Branch Name", f: "office", type: "uuid", lookup: "offices" }, NAME_COND],
  fields: [
    BRANCH("Branch Name", "office_name"),
    { k: "audit_type_text", t: "Type of Audit", disp: "audit_kind" },
    { k: "para_no", t: "Para No." },
    { k: "title", t: "Title of Objection", type: "area", req: true },
    { k: "irregularity_amount_poisha", t: "Related Amount", type: "money" },
    { k: "comments", t: "Comments", type: "area" },
  ],
  status: noStatus,
  editable: (r) => r.source === "register",
  emp: ["employee"],
};

