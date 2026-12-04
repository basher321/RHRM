// Payroll setup and run screens on the spec 39 APIs (/api/v1/pay-components, /payrolls,
// /pay-groups, /pay-cycles, /pay-calendars, /pay-runs, /receivables, /payables,
// /pay-fixation-batches) and the tax slabs register. Each API follows the register contract
// (list, one, create, edit, {id}/{action}), so the generic Register screen drives them.

import type { FieldDef, RegisterDef, Row } from "@/components/Register";
import { act, coded, date, DESIG_COL, EMP_CONDS, EMP_COLS, EMP_FIELD, EMP_VIEW, money, opts, REG, statusOf, st, text, x100 } from "./common";

const PAY = "payroll_runs";
export const PAYROLL_LINKS = [
  { label: "Pay components", key: "pay.comps" },
  { label: "Payrolls", key: "pay.payrolls" },
  { label: "Pay groups", key: "pay.groups" },
  { label: "Pay cycles", key: "pay.cycles" },
  { label: "Pay calendars", key: "pay.calendars" },
  { label: "Pay runs", key: "pay.runs" },
  { label: "Receivables", key: "pay.recv" },
  { label: "Payables", key: "pay.payables" },
  { label: "Increment batches", key: "pay.batches" },
  { label: "Tax slabs", key: "tax.slabs" },
  { label: "Tax years", key: "tax.years" },
  { label: "Tax profiles", key: "tax.profiles" },
  { label: "Bonus types", key: "pay.bonus" },
  { label: "DA rates", key: "pay.da" },
];
const links = (self: string) => PAYROLL_LINKS.filter((l) => l.key !== self);
const active = (r: Row) => (r.is_active === false ? "Inactive" : "Active");
const ACTIVE = { t: "Active", f: "active", type: "uuid" as const, opts: [["true", "Yes"], ["false", "No"]] as [string, string][] };

const CALC = opts(["fixed", "percent_of", "formula", "input"]);
const FREQ = opts(["monthly", "quarterly", "half_yearly", "yearly", "one_time"]);
const ROUND = opts(["half_up", "up", "down"]);
const PRORATE = opts(["none", "calendar_days", "paid_days"]);
const OVERRIDE = opts(["none", "group", "employee"]);

/** How the current version calculates, in words ("45% of BASIC", "Tk 1,500", a formula). */
function calcText(r: Row): string {
  const c = String(r.calc_type ?? "");
  if (c === "fixed") return `Tk ${(Number(r.fixed_poisha ?? 0) / 100).toLocaleString("en-IN")}`;
  if (c === "percent_of") return `${(Number(r.rate_bps ?? 0) / 100).toFixed(2)}% of ${String(r.base_component_code ?? "")}`;
  if (c === "formula") return String(r.formula ?? "");
  if (c === "input") return "Entered per run";
  return "";
}

export const VERSION_FIELDS: FieldDef[] = [
  { k: "effective_from", t: "Effective from", type: "date", req: true, help: "The open version ends the day before." },
  { k: "calc_type", t: "Calculation", type: "select", opts: CALC, req: true },
  { k: "fixed_poisha", t: "Fixed amount", type: "money", help: "For a fixed calculation." },
  { k: "rate_bps", t: "Rate (%)", type: "x100", help: "For percent of another component." },
  { k: "base_component_code", t: "Percent of (component code)", help: "e.g. BASIC" },
  { k: "formula", t: "Formula", type: "area", help: "Uses component codes and variables, e.g. ROUND(BASIC * 45 / 100, 100). Check it on the Pay components screen." },
  { k: "processing_order", t: "Processing order", type: "number", req: true, help: "Lower numbers are calculated first; a component can use only lower ones." },
  { k: "frequency", t: "Frequency", type: "select", opts: FREQ },
  { k: "pay_months", t: "Pay months (1-12, comma separated)", type: "numlist", help: "Needed unless monthly." },
  { k: "rounding_mode", t: "Rounding", type: "select", opts: ROUND },
  { k: "rounding_step_poisha", t: "Round to (Tk)", type: "money" },
  { k: "proration", t: "Proration", type: "select", opts: PRORATE },
  { k: "override_level", t: "Overrides allowed", type: "select", opts: OVERRIDE },
  { k: "min_poisha", t: "Minimum", type: "money" },
  { k: "max_poisha", t: "Maximum", type: "money" },
];

export const PAY_COMPONENTS: RegisterDef = {
  key: "pay.comps",
  title: "Pay Components and Rules",
  sub: "Earnings, deductions and employer contributions with their dated rules. A new rule (version) starts from a date; a rule already used by a pay run cannot change.",
  url: "/api/v1/pay-components",
  resource: PAY,
  cols: [
    text("component_code", "Code", "code"),
    text("name_en", "Component"),
    coded("component_kind", "Type"),
    { t: "Rule", k: "formula", fmt: calcText },
    coded("frequency", "Frequency"),
    coded("rounding_mode", "Rounding"),
    text("processing_order", "Order", "processing_order"),
    date("effective_from", "Rule from"),
  ],
  conds: [{ t: "Type", f: "kind", type: "text", opts: opts(["earning", "deduction", "employer", "info"]) }, { t: "Calculation", f: "calc_type", type: "text", opts: CALC }, ACTIVE],
  fields: [
    { k: "component_code", t: "Code", req: true, edit: false, help: "Capital letters, digits and _ (e.g. HOUSE_RENT)." },
    { k: "name_en", t: "Name", req: true },
    { k: "name_bn", t: "Name (Bengali)" },
    { k: "component_kind", t: "Type", type: "select", opts: opts(["earning", "deduction", "employer", "info"]), req: true, edit: false },
    { k: "is_taxable", t: "Taxable", type: "bool" },
    { k: "payslip_order", t: "Order on payslip", type: "number" },
    { k: "report_group", t: "Report group" },
    { k: "calc_type", t: "Calculation", viewOnly: true },
    { k: "formula", t: "Formula", viewOnly: true },
    { k: "depends_on", t: "Uses", viewOnly: true },
  ],
  status: active,
  editable: (r) => r.is_active !== false,
  links: links("pay.comps"),
  actions: [
    act("New rule version", "versions", "edit", (r) => r.is_active !== false, { ask: VERSION_FIELDS, pri: true }),
    act("Deactivate", "deactivate", "edit", (r) => r.is_active !== false, { bad: true }),
  ],
};

export const PAYROLLS: RegisterDef = {
  key: "pay.payrolls",
  title: "Payrolls",
  sub: "Officers and staff run as separate payrolls; each employee must match exactly one payroll by staff category (and class).",
  url: "/api/v1/payrolls",
  resource: PAY,
  cols: [text("payroll_code", "Code", "code"), text("name_en", "Payroll"), { t: "Staff categories", k: "staff_categories" }, { t: "Classes", k: "class_codes" }, text("sort_order", "Order")],
  conds: [ACTIVE],
  fields: [
    { k: "payroll_code", t: "Code", req: true, edit: false },
    { k: "name_en", t: "Name", req: true },
    { k: "staff_categories", t: "Staff categories (executive, officer, staff)", type: "list", req: true },
    { k: "class_codes", t: "Employee classes (empty = all)", type: "list" },
    { k: "sort_order", t: "Order", type: "number" },
    { k: "is_active", t: "Active", type: "bool", create: false },
  ],
  status: active,
  editable: () => true,
  links: links("pay.payrolls"),
};

export const PAY_GROUPS: RegisterDef = {
  key: "pay.groups",
  title: "Pay Groups",
  sub: "Groups of employees inside a payroll and the components they get. Rules (grade, class, office level, gender, designation) and components are kept per group.",
  url: "/api/v1/pay-groups",
  resource: PAY,
  cols: [text("group_code", "Code", "code"), text("name_en", "Group"), text("payroll_code", "Payroll")],
  conds: [ACTIVE],
  fields: [
    { k: "group_code", t: "Code", req: true, edit: false },
    { k: "name_en", t: "Name", req: true },
    { k: "payroll_id", t: "Payroll", req: true, edit: false, help: "Payroll id (see Payrolls)." },
    { k: "is_active", t: "Active", type: "bool", create: false },
  ],
  status: active,
  editable: () => true,
  links: links("pay.groups"),
};

export const PAY_CYCLES: RegisterDef = {
  key: "pay.cycles",
  title: "Pay Cycles",
  sub: "Normal monthly, off-cycle and bonus cycles.",
  url: "/api/v1/pay-cycles",
  resource: PAY,
  cols: [text("cycle_code", "Code", "code"), text("name_en", "Cycle"), coded("cycle_kind", "Kind")],
  conds: [{ t: "Kind", f: "kind", type: "text", opts: opts(["normal", "off_cycle", "bonus"]) }, ACTIVE],
  fields: [
    { k: "cycle_code", t: "Code", req: true, edit: false },
    { k: "cycle_kind", t: "Kind", type: "select", opts: opts(["normal", "off_cycle", "bonus"]), req: true, edit: false },
    { k: "name_en", t: "Name", req: true },
    { k: "is_active", t: "Active", type: "bool", create: false },
  ],
  status: active,
  editable: () => true,
  links: links("pay.cycles"),
};

export const PAY_CALENDARS: RegisterDef = {
  key: "pay.calendars",
  title: "Pay Calendars",
  sub: "Periods of each cycle with their pay date. A calendar closes when its run is finalised.",
  url: "/api/v1/pay-calendars",
  resource: PAY,
  cols: [text("cycle_code", "Cycle"), text("period_key", "Period", "period"), date("period_start", "From", "start"), date("period_end", "To"), date("pay_date", "Pay date"), { t: "Closed", k: "is_closed", fmt: (r) => (r.is_closed ? "Yes" : "No") }],
  conds: [{ t: "Closed", f: "closed", type: "uuid", opts: [["true", "Yes"], ["false", "No"]] }],
  fields: [
    { k: "cycle_id", t: "Cycle", req: true, edit: false, help: "Cycle id (see Pay cycles)." },
    { k: "period_key", t: "Period (e.g. 2026-11)", req: true, edit: false },
    { k: "period_start", t: "From", type: "date", req: true },
    { k: "period_end", t: "To", type: "date", req: true },
    { k: "pay_date", t: "Pay date", type: "date", req: true },
  ],
  status: () => "",
  editable: (r) => !r.is_closed,
  links: links("pay.calendars"),
};

const runVer = (label: string, path: string, perm: "edit" | "approve", when: (r: Row) => boolean, more = {}) => act(label, path, perm, when, more);

export const PAY_RUNS: RegisterDef = {
  key: "pay.runs",
  title: "Pay Runs",
  sub: "Every run with its totals. Calculate, reset and re-run while not finalised; a second user approves and finalises.",
  url: "/api/v1/pay-runs",
  resource: PAY,
  cols: [text("run_no", "Run no.", "run_no"), text("payroll_code", "Payroll"), text("period_key", "Period", "period"), text("office_scope_name_en", "Office scope"), text("employees", "Employees"), text("held", "Held"), money("gross_poisha", "Gross"), money("deductions_poisha", "Deductions"), money("net_poisha", "Net pay")],
  conds: [{ t: "Status", f: "status", type: "text", opts: opts(["draft", "calculated", "approved", "finalised", "cancelled"]) }],
  fields: [
    { k: "payroll_id", t: "Payroll", req: true, help: "Payroll id." },
    { k: "calendar_id", t: "Calendar", req: true, help: "Calendar id." },
    { k: "office_scope_id", t: "Only offices under", type: "lookup", lookup: "offices", disp: "office_scope_name_en" },
    { k: "component_codes", t: "Only these components (comma separated)", type: "list" },
    { k: "attempt_no", t: "Re-runs", viewOnly: true },
  ],
  status: statusOf,
  editable: () => false,
  noCreate: true,
  links: links("pay.runs"),
  actions: [
    runVer("Calculate", "calculate", "edit", st("draft"), { pri: true }),
    runVer("Reset", "reset", "edit", st("calculated", "approved")),
    runVer("Approve", "approve", "approve", st("calculated"), { pri: true }),
    runVer("Finalise", "finalise", "approve", st("approved"), { pri: true }),
    runVer("Cancel", "cancel", "edit", st("draft"), { bad: true }),
  ],
};

const RECV_KINDS = opts(["advance_salary", "advance_ta", "advance_misc", "audit_objection_claim", "disciplinary_claim", "income_tax_claim"]);
export const RECEIVABLES: RegisterDef = {
  key: "pay.recv",
  title: "Receivables",
  sub: "Amounts recovered from salary in instalments (advances, claims). A second user approves; finalised pay runs recover them.",
  url: "/api/v1/receivables",
  resource: PAY,
  cols: [...EMP_COLS, DESIG_COL, coded("receivable_kind", "Kind"), money("amount_poisha", "Amount"), money("installment_poisha", "Instalment"), money("recovered_poisha", "Recovered"), date("start_month", "From month", "start_month")],
  conds: [...EMP_CONDS, { t: "Kind", f: "kind", type: "text", opts: RECV_KINDS }, { t: "Status", f: "status", type: "text", opts: opts(["draft", "approved", "recovered", "cancelled"]) }],
  fields: [
    EMP_FIELD,
    ...EMP_VIEW,
    { k: "receivable_kind", t: "Kind", type: "select", opts: RECV_KINDS, req: true, edit: false },
    { k: "amount_poisha", t: "Amount", type: "money", req: true },
    { k: "installment_poisha", t: "Monthly instalment", type: "money", req: true },
    { k: "start_month", t: "First month (1st day)", type: "date", req: true },
    { k: "source_ref", t: "Reference" },
    { k: "reason", t: "Reason", type: "area", req: true },
  ],
  status: statusOf,
  editable: st("draft"),
  emp: ["employee"],
  links: links("pay.recv"),
  actions: [act("Approve", "approve", "approve", st("draft"), { pri: true }), act("Cancel", "cancel", "edit", st("draft", "approved"), { bad: true })],
};

const PAYABLE_KINDS = opts(["salary", "ta_bill", "misc", "audit_objection_disposal", "income_tax"]);
export const PAYABLES: RegisterDef = {
  key: "pay.payables",
  title: "Payables",
  sub: "Amounts owed to employees: paid by the next pay run, or by bank / cash and marked paid here.",
  url: "/api/v1/payables",
  resource: PAY,
  cols: [...EMP_COLS, DESIG_COL, coded("payable_kind", "Kind"), money("amount_poisha", "Amount"), coded("pay_via", "Paid by"), date("paid_on", "Paid on")],
  conds: [...EMP_CONDS, { t: "Kind", f: "kind", type: "text", opts: PAYABLE_KINDS }, { t: "Status", f: "status", type: "text", opts: opts(["draft", "approved", "paid", "cancelled"]) }],
  fields: [
    EMP_FIELD,
    ...EMP_VIEW,
    { k: "payable_kind", t: "Kind", type: "select", opts: PAYABLE_KINDS, req: true, edit: false },
    { k: "amount_poisha", t: "Amount", type: "money", req: true },
    { k: "pay_via", t: "Paid by", type: "select", opts: opts(["payroll", "bank", "cash"]), req: true },
    { k: "source_ref", t: "Reference" },
    { k: "reason", t: "Reason", type: "area", req: true },
  ],
  status: statusOf,
  editable: st("draft"),
  emp: ["employee"],
  links: links("pay.payables"),
  actions: [
    act("Approve", "approve", "approve", st("draft"), { pri: true }),
    act("Mark paid", "mark-paid", "edit", (r) => r.status === "approved" && r.pay_via !== "payroll", { ask: [{ k: "paid_on", t: "Paid on", type: "date", req: true }] }),
    act("Cancel", "cancel", "edit", st("draft", "approved"), { bad: true }),
  ],
};

export const FIXATION_BATCHES: RegisterDef = {
  key: "pay.batches",
  title: "Pay Fixation Batches",
  sub: "Annual increment and pay scale change batches. Issue a batch (second user) to put all its fixations in force.",
  url: "/api/v1/pay-fixation-batches",
  resource: "pay_fixation",
  cols: [text("batch_code", "Batch", "code"), coded("batch_kind", "Kind"), date("run_date", "Date", "run_date"), text("fixations", "Fixations"), text("description", "Description")],
  conds: [{ t: "Kind", f: "kind", type: "text", opts: opts(["annual_increment", "national_pay_scale", "other"]) }, { t: "Status", f: "status", type: "text", opts: opts(["draft", "issued", "cancelled"]) }],
  fields: [],
  status: statusOf,
  editable: () => false,
  noCreate: true,
  links: links("pay.batches"),
  tools: [
    {
      label: "Annual increment run",
      url: "/api/v1/pay-fixations/increment-run",
      perm: "create",
      ask: [
        { k: "increment_date", t: "Increment date", type: "date", req: true },
        { k: "dry_run", t: "Dry run only (Yes = nothing is saved)", type: "bool", req: true },
      ],
      done: (a) =>
        `${a.dry_run ? "Dry run" : "Batch created"}: ` +
        Object.entries((a.counts as Record<string, number>) ?? {})
          .map(([k, n]) => `${k.replace(/_/g, " ")} ${n}`)
          .join(", "),
    },
  ],
  actions: [act("Issue", "issue", "approve", st("draft"), { pri: true }), act("Cancel", "cancel", "edit", st("draft"), { bad: true })],
};

export const TAX_SLABS: RegisterDef = {
  key: "tax.slabs",
  title: "Tax Slabs",
  sub: "Annual slabs per fiscal year and taxpayer category. An empty width means the remaining income. Confirm against the current Finance Act before use.",
  url: REG("tax.slabs"),
  resource: "income_tax",
  cols: [text("fiscal_year", "Fiscal year", "year"), coded("taxpayer_category", "Taxpayer"), text("slab_order", "Slab", "order"), money("slab_width_poisha", "Slab width"), x100("rate_bps", "Rate %")],
  conds: [{ t: "Fiscal year", f: "year", type: "int" }, { t: "Taxpayer", f: "category", type: "text", opts: opts(["general", "female_senior", "disabled", "freedom_fighter", "third_gender"]) }],
  fields: [
    { k: "fiscal_year", t: "Fiscal year (start year, 2025 = FY 2025-26)", type: "number", req: true, edit: false },
    { k: "taxpayer_category", t: "Taxpayer", type: "select", opts: opts(["general", "female_senior", "disabled", "freedom_fighter", "third_gender"]), req: true, edit: false },
    { k: "slab_order", t: "Slab no.", type: "number", req: true, edit: false },
    { k: "slab_width_poisha", t: "Slab width (empty = rest)", type: "money" },
    { k: "rate_bps", t: "Rate (%)", type: "x100", req: true },
  ],
  status: () => "",
  editable: () => true,
  links: links("tax.slabs"),
};

export const TAX_YEARS: RegisterDef = {
  key: "tax.years",
  title: "Tax Years",
  sub: "Fiscal years for income tax (2025 = FY 2025-26). Slabs and rules change only while the year is open; closing settles every employee's tax.",
  url: "/api/v1/tax/years",
  resource: "income_tax",
  cols: [text("fiscal_year", "Fiscal year", "year"), date("closed_at", "Closed on")],
  conds: [{ t: "Status", f: "status", type: "text", opts: opts(["open", "closed"]) }],
  fields: [{ k: "fiscal_year", t: "Fiscal year (start year)", type: "number", req: true }],
  status: statusOf,
  editable: () => false,
  links: links("tax.years"),
  tools: [
    {
      label: "Close a tax year",
      url: (v) => `/api/v1/tax/years/${encodeURIComponent(v.fiscal_year ?? "")}/close`,
      pathKeys: ["fiscal_year"],
      perm: "approve",
      ask: [{ k: "fiscal_year", t: "Fiscal year to close", type: "number", req: true, help: "Creates payables / receivables for the differences. Cannot be undone." }],
      done: (a) => `Closed: ${String(a.employees ?? 0)} employee(s), ${String(a.payables ?? 0)} payable(s), ${String(a.receivables ?? 0)} receivable(s).`,
    },
    {
      label: "Tax calculator",
      url: "/api/v1/tax/calculator",
      perm: "create",
      ask: [
        { k: "fiscal_year", t: "Fiscal year", type: "number", req: true },
        { k: "category", t: "Taxpayer", type: "select", opts: opts(["general", "female_senior", "disabled", "freedom_fighter", "third_gender"]), req: true },
        { k: "income_poisha", t: "Taxable income", type: "money", req: true },
      ],
      done: (a) => `Tax on Tk ${(Number(a.income_poisha) / 100).toLocaleString("en-IN")}: Tk ${(Number(a.tax_poisha) / 100).toLocaleString("en-IN")}`,
    },
  ],
};

export const TAX_PROFILES: RegisterDef = {
  key: "tax.profiles",
  title: "Tax Profiles",
  sub: "Each employee's taxpayer category, area, declared investment and other income per fiscal year. Employees can also keep their own profile.",
  url: "/api/v1/tax/profiles",
  resource: "income_tax",
  cols: [...EMP_COLS, text("fiscal_year", "Fiscal year", "fiscal_year"), coded("taxpayer_category", "Taxpayer"), coded("area", "Area"), money("declared_investment_poisha", "Investment"), money("other_income_poisha", "Other income")],
  conds: [...EMP_CONDS, { t: "Fiscal year", f: "fiscal_year", type: "int" }, { t: "Area", f: "area", type: "text", opts: opts(["city_corp", "other_city", "other_area"]) }],
  fields: [],
  status: () => "",
  editable: () => false,
  noCreate: true,
  emp: ["employee"],
  links: links("tax.profiles"),
};

export const BONUS_TYPES: RegisterDef = {
  key: "pay.bonus",
  title: "Bonus Types",
  sub: "Festival, Bengali new year, LFA, incentive and other bonuses: basis, minimum service and once-a-year rule. Run a bonus from Pay runs (POST /bonus-runs).",
  url: "/api/v1/bonus-types",
  resource: "salary_allowances",
  cols: [text("bonus_code", "Code", "code"), text("name_en", "Bonus"), text("component_code", "Component"), coded("amount_basis", "Basis"), x100("basic_multiple_bps", "x Basic"), text("min_service_months", "Min. service (months)")],
  conds: [ACTIVE],
  fields: [
    { k: "name_en", t: "Name", req: true },
    { k: "name_bn", t: "Name (Bengali)" },
    { k: "basic_multiple_bps", t: "Times basic (1.00 = one basic)", type: "x100" },
    { k: "min_service_months", t: "Minimum service (months)", type: "number" },
    { k: "once_per_fiscal_year", t: "Once per fiscal year", type: "bool" },
    { k: "is_active", t: "Active", type: "bool" },
  ],
  status: active,
  editable: () => true,
  noCreate: true,
  links: links("pay.bonus"),
};

export const DA_RATES: RegisterDef = {
  key: "pay.da",
  title: "DA Rates",
  sub: "Daily allowance per day by grade for T.A. bills. Close a rate (end date) before adding a new one for the same grades.",
  url: "/api/v1/ta/da-rates",
  resource: "salary_allowances",
  cols: [text("grade_from", "Grade from", "grade_from"), text("grade_to", "Grade to"), money("da_per_day_poisha", "DA per day"), date("effective_from", "From", "effective_from"), date("effective_to", "Until")],
  conds: [],
  fields: [
    { k: "grade_from", t: "Grade from", type: "number", req: true, edit: false },
    { k: "grade_to", t: "Grade to", type: "number", req: true, edit: false },
    { k: "da_per_day_poisha", t: "DA per day", type: "money", req: true, edit: false },
    { k: "effective_from", t: "From", type: "date", req: true, edit: false },
    { k: "effective_to", t: "Until (exclusive)", type: "date" },
  ],
  status: (r) => (r.effective_to ? "Closed" : "Current"),
  editable: (r) => !r.effective_to,
  links: links("pay.da"),
};

export const PAYROLL_REGISTERS: RegisterDef[] = [PAY_COMPONENTS, PAYROLLS, PAY_GROUPS, PAY_CYCLES, PAY_CALENDARS, PAY_RUNS, RECEIVABLES, PAYABLES, FIXATION_BATCHES, TAX_SLABS, TAX_YEARS, TAX_PROFILES, BONUS_TYPES, DA_RATES];
