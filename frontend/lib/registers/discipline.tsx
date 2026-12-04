// GAP-03 / GAP-05 (spec 903): charge sheets, show causes, suspensions, punishments, PF liens,
// PF interest runs and the medical eligibility rules of each claim type.

import type { FieldDef, RegisterDef } from "@/components/Register";
import { act, coded, date, EMP_COLS, EMP_CONDS, EMP_FIELD, EMP_VIEW, money, NEXT_NO, opts, REG, ro, st, text, x100 } from "./common";

const DISC_LINKS = [
  { label: "Charge sheets", key: "disc.cs" },
  { label: "Show causes", key: "disc.sc" },
  { label: "Suspensions", key: "disc.susp" },
  { label: "Punishments", key: "disc.pun" },
];
const others = (self: string) => DISC_LINKS.filter((l) => l.key !== self);
const CANCEL: FieldDef[] = [{ k: "cancel_reason", t: "Reason", type: "area", req: true }];

export const CHARGE_SHEETS: RegisterDef = {
  key: "disc.cs",
  title: "Charge Sheets",
  sub: "Charge sheets from audit 1st-part objections, special audit or complaints: issue, reply, inquiry and decision.",
  url: REG("disc.cs"),
  resource: "disciplinary_cases",
  cols: [text("order_no", "Order No."), date("order_date", "Date", "order_date"), ...EMP_COLS, coded("source", "Source"), text("allegations", "Allegations"), coded("decision", "Decision")],
  conds: [...EMP_CONDS, { t: "Status", f: "status", type: "text", opts: opts(["draft", "issued", "reply_received", "under_inquiry", "decided", "cancelled"]) }, { t: "Source", f: "source", type: "text", opts: opts(["audit_part1", "special_audit", "complaint", "icc", "other"]) }],
  fields: [
    { k: "order_no", t: "Order No.", help: NEXT_NO, edit: false },
    { k: "order_date", t: "Date", type: "date", req: true },
    EMP_FIELD,
    ...EMP_VIEW,
    { k: "source", t: "Source", type: "select", opts: [["audit_part1", "Audit 1st part"], ["special_audit", "Special audit"], ["complaint", "Complaint"], ["icc", "ICC"], ["other", "Other"]], req: true, edit: false },
    { k: "source_ref", t: "Reference (para / complaint no.)" },
    { k: "allegations", t: "Allegations", type: "area", req: true },
    { k: "reply_due_date", t: "Reply due", type: "date" },
    { k: "comments", t: "Comments", type: "area" },
    ro("reply_received_on", "Reply received", "date"),
    ro("inquiry_officer_name_en", "Inquiry officer"),
    ro("decision_on", "Decision date", "date"),
    ro("decision_order_no", "Decision order no."),
  ],
  links: others("disc.cs"),
  actions: [
    act("Issue", "issue", "approve", st("draft"), { pri: true }),
    act("Reply received", "reply", "edit", st("issued"), { ask: [{ k: "reply_received_on", t: "Reply received on", type: "date", req: true }] }),
    act("Inquiry", "inquiry", "edit", st("issued", "reply_received"), { ask: [{ k: "inquiry_officer_id", t: "Inquiry officer", type: "employee", req: true }] }),
    act("Decide", "decide", "approve", st("issued", "reply_received", "under_inquiry"), {
      ask: [
        { k: "decision", t: "Decision", type: "select", opts: opts(["exonerated", "warning", "punished", "withdrawn"]), req: true },
        { k: "decision_on", t: "Decision date", type: "date", req: true },
        { k: "decision_order_no", t: "Decision order no.", req: true },
        { k: "inquiry_report_on", t: "Inquiry report date", type: "date" },
      ],
      pri: true,
    }),
    act("Cancel", "cancel", "edit", st("draft", "issued"), { ask: CANCEL, bad: true }),
  ],
  emp: ["employee"],
};

export const SHOW_CAUSES: RegisterDef = {
  key: "disc.sc",
  title: "Show Causes",
  sub: "Show cause letters for 2nd-part objections and complaints: issue, record the reply and decide.",
  url: REG("disc.sc"),
  resource: "audit_observations",
  cols: [text("show_cause_no", "Show Cause No."), date("issue_date", "Date", "issue_date"), text("employee_name_en", "To (employee)"), text("to_office_name_en", "To (office)"), text("subject", "Subject"), coded("decision", "Decision")],
  conds: [{ t: "Status", f: "status", type: "text", opts: opts(["draft", "issued", "replied", "decided", "cancelled"]) }, { t: "Issue date", f: "issue_date", type: "date" }],
  fields: [
    { k: "show_cause_no", t: "Show Cause No.", help: NEXT_NO, edit: false },
    { k: "to_employee_id", t: "To (employee)", type: "employee", disp: "employee_name_en", edit: false },
    { k: "to_office_id", t: "To (office)", type: "lookup", lookup: "offices", disp: "to_office_name_en", edit: false },
    { k: "subject", t: "Subject", req: true },
    { k: "details", t: "Details", type: "area", req: true },
    ro("issue_date", "Issue date", "date"),
    ro("reply_due_date", "Reply due", "date"),
    ro("observation_title", "Audit observation"),
    ro("reply_text", "Reply"),
    ro("decision_note", "Decision note"),
  ],
  links: [...others("disc.sc"), { label: "Audit Observation Register", key: "comp.comp" }],
  actions: [
    act("Issue", "issue", "approve", st("draft"), { ask: [{ k: "issue_date", t: "Issue date", type: "date" }, { k: "reply_due_date", t: "Reply due", type: "date", req: true }], pri: true }),
    act("Reply received", "reply", "edit", st("issued"), { ask: [{ k: "reply_text", t: "Reply", type: "area", req: true }, { k: "reply_received_on", t: "Received on", type: "date", req: true }] }),
    act("Decide", "decide", "approve", st("replied"), { ask: [{ k: "decision", t: "Decision", type: "select", opts: [["satisfactory", "Satisfactory"], ["not_satisfactory", "Not satisfactory"]], req: true }, { k: "decision_note", t: "Note", type: "area" }], pri: true }),
    act("Cancel", "cancel", "edit", st("draft", "issued"), { bad: true }),
  ],
  emp: ["employee"],
};

export const SUSPENSIONS: RegisterDef = {
  key: "disc.susp",
  title: "Suspensions",
  sub: "Suspension orders with subsistence allowance; revoke with the outcome.",
  url: REG("disc.susp"),
  resource: "disciplinary_cases",
  cols: [text("order_no", "Order No."), ...EMP_COLS, date("effective_from", "From", "effective_from"), text("subsistence_pct", "Subsistence %"), date("revoked_on", "Revoked on"), coded("revoke_outcome", "Outcome")],
  conds: [...EMP_CONDS, { t: "Status", f: "status", type: "text", opts: opts(["draft", "issued", "revoked", "cancelled"]) }],
  fields: [
    { k: "order_no", t: "Order No.", help: NEXT_NO, edit: false },
    { k: "order_date", t: "Order date", type: "date", req: true },
    EMP_FIELD,
    ...EMP_VIEW,
    { k: "reason", t: "Reason", type: "area", req: true },
    { k: "effective_from", t: "Effective from", type: "date", req: true },
    { k: "subsistence_bps", t: "Subsistence allowance (%)", type: "x100" },
    { k: "comments", t: "Comments", type: "area" },
    ro("revoke_order_no", "Revoke order no."),
  ],
  links: others("disc.susp"),
  actions: [
    act("Issue", "issue", "approve", st("draft"), { pri: true }),
    act("Revoke", "revoke", "approve", st("issued"), {
      ask: [
        { k: "revoke_order_no", t: "Revoke order no." },
        { k: "revoked_on", t: "Revoked on", type: "date", req: true },
        { k: "revoke_outcome", t: "Outcome", type: "select", opts: [["reinstated", "Reinstated"], ["reinstated_full_pay", "Reinstated with full pay"], ["separated", "Separated"]], req: true },
      ],
    }),
    act("Cancel", "cancel", "edit", st("draft"), { ask: CANCEL, bad: true }),
  ],
  emp: ["employee"],
};

const PUNISHMENT_KINDS: [string, string][] = [
  ["censure", "Censure"],
  ["withholding_increment", "Withholding increment"],
  ["withholding_promotion", "Withholding promotion"],
  ["recovery_from_pay", "Recovery from pay"],
  ["reduction_lower_scale", "Lower scale"],
  ["reduction_lower_grade", "Lower grade"],
  ["reduction_lower_post", "Lower post"],
  ["compulsory_retirement", "Compulsory retirement"],
  ["removal", "Removal"],
  ["dismissal", "Dismissal"],
];

export const PUNISHMENTS: RegisterDef = {
  key: "disc.pun",
  title: "Punishments",
  sub: "Punishment orders (minor and major). Major punishments need a charge sheet; a lower scale / grade is then fixed in Pay Fixation.",
  url: REG("disc.pun"),
  resource: "disciplinary_cases",
  cols: [text("order_no", "Order No."), ...EMP_COLS, { t: "Punishment", k: "punishment_kind", fmt: (r) => PUNISHMENT_KINDS.find(([v]) => v === r.punishment_kind)?.[1] ?? "" }, date("effective_from", "From", "effective_from"), date("effective_to", "To"), money("recovery_amount_poisha", "Recovery")],
  conds: [...EMP_CONDS, { t: "Status", f: "status", type: "text", opts: opts(["draft", "issued", "cancelled"]) }, { t: "Punishment", f: "kind", type: "text", opts: PUNISHMENT_KINDS }],
  fields: [
    { k: "order_no", t: "Order No.", help: NEXT_NO, edit: false },
    { k: "order_date", t: "Order date", type: "date", req: true },
    EMP_FIELD,
    ...EMP_VIEW,
    { k: "punishment_kind", t: "Punishment", type: "select", opts: PUNISHMENT_KINDS, req: true, edit: false },
    { k: "severity", t: "Severity" },
    { k: "effective_from", t: "From", type: "date", req: true },
    { k: "effective_to", t: "To", type: "date" },
    { k: "increments_withheld", t: "Increments withheld", type: "number" },
    { k: "recovery_amount_poisha", t: "Recovery amount", type: "money" },
    { k: "details", t: "Details", type: "area" },
    { k: "comments", t: "Comments", type: "area" },
  ],
  links: others("disc.pun"),
  actions: [act("Issue", "issue", "approve", st("draft"), { pri: true }), act("Cancel", "cancel", "edit", st("draft"), { ask: CANCEL, bad: true })],
  emp: ["employee"],
};

export const PF_LIENS: RegisterDef = {
  key: "pf.lien",
  title: "PF Lien Marks",
  sub: "Lien marked on a PF balance (for example against a loan); release it when cleared.",
  url: REG("pf.lien"),
  resource: "provident_fund",
  cols: [text("index_no", "Index No."), ...EMP_COLS, money("amount_poisha", "Amount"), text("reason", "Reason"), date("marked_on", "Marked on", "marked_on"), date("released_on", "Released on")],
  conds: [...EMP_CONDS, { t: "Marked on", f: "marked_on", type: "date" }, { t: "Released", f: "released", type: "date" }],
  fields: [
    { k: "account_id", t: "Index No.", type: "lookup", lookup: "pf_accounts", disp: "index_no", req: true, edit: false },
    ro("employee_name_en", "Employee Name"),
    { k: "amount_poisha", t: "Amount", type: "money", req: true },
    { k: "reason", t: "Reason", type: "area", req: true },
    { k: "marked_on", t: "Marked on", type: "date", req: true, edit: false },
  ],
  status: (r) => (r.released_on ? "Released" : "Marked"),
  editable: (r) => !r.released_on,
  links: [{ label: "PF Ledger", key: "pf.ledger" }],
  actions: [act("Release", "release", "approve", (r) => !r.released_on, { ask: [{ k: "released_on", t: "Released on", type: "date", req: true }] })],
  emp: ["employee"],
};

export const PF_INTEREST: RegisterDef = {
  key: "pf.int",
  title: "PF Interest Runs",
  sub: "Yearly interest on 30 June: balance rate, July-December and January-June subscription rates. Calculate, check, then post to the ledger.",
  url: REG("pf.int"),
  resource: "provident_fund",
  cols: [text("fiscal_year_label", "Fiscal Year", "year"), x100("balance_rate_bps", "Balance rate %"), x100("jul_dec_rate_bps", "Jul-Dec rate %"), x100("jan_jun_rate_bps", "Jan-Jun rate %"), text("line_count", "Accounts")],
  conds: [{ t: "Status", f: "status", type: "text", opts: opts(["draft", "posted", "cancelled"]) }, { t: "Year", f: "year", type: "int" }],
  fields: [
    { k: "fiscal_year", t: "Fiscal year (start year)", type: "number", req: true, edit: false },
    { k: "balance_rate_bps", t: "Rate on the previous balance (%)", type: "x100", req: true, help: "CONFIRM WITH RAKUB (reference: 13%)." },
    { k: "jul_dec_rate_bps", t: "Rate on July-December subscription (%)", type: "x100", req: true, help: "CONFIRM WITH RAKUB (reference: 9.2%)." },
    { k: "jan_jun_rate_bps", t: "Rate on January-June subscription (%)", type: "x100", req: true, help: "CONFIRM WITH RAKUB (reference: 2.77%)." },
  ],
  links: [{ label: "PF Ledger", key: "pf.ledger" }],
  actions: [
    act("Calculate", "calculate", "edit", st("draft"), { pri: true }),
    act("Post to ledger", "post", "approve", st("draft"), { pri: true }),
    act("Cancel", "cancel", "edit", st("draft"), { bad: true }),
  ],
};

export const ELIGIBILITY_COLS = [
  text("grade_from", "Grade from"),
  text("grade_to", "Grade to"),
  coded("covers", "Covers"),
  text("reimburse_pct", "Reimburse %"),
  money("max_per_claim_poisha", "Max per claim"),
  money("max_per_year_poisha", "Max per year"),
  date("effective_from", "From"),
];
export const ELIGIBILITY_FIELDS: FieldDef[] = [
  { k: "grade_from", t: "Grade from", type: "number", req: true },
  { k: "grade_to", t: "Grade to", type: "number", req: true },
  { k: "covers", t: "Covers", type: "select", opts: [["self", "Self"], ["family", "Family"], ["both", "Self and family"]], req: true },
  { k: "reimburse_bps", t: "Reimburse (%)", type: "x100", req: true },
  { k: "max_per_claim_poisha", t: "Maximum per claim", type: "money" },
  { k: "max_per_year_poisha", t: "Maximum per year", type: "money" },
  { k: "max_claims_per_year", t: "Claims per year", type: "number" },
  { k: "min_service_months", t: "Minimum service (months)", type: "number" },
  { k: "effective_from", t: "Effective from", type: "date", req: true, edit: false },
  { k: "effective_to", t: "Effective to", type: "date" },
  { k: "remarks", t: "Rule description", type: "area" },
];
