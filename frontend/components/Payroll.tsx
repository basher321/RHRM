"use client";

// Payroll (payroll() and slipModal() in the design) on the spec 39 API. Run payroll: month,
// payroll group and pay cycle pick the calendar and run; Run / Re-run calculates (a re-run
// resets first); a second user approves and finalises, after which the run is locked.
// Pay components and rules, and Tax slabs, are register screens on the same page.

import Link from "next/link";
import { useCallback, useEffect, useState } from "react";
import { api, type Page } from "@/lib/api";
import { CO, pageHref } from "@/lib/company";
import { readError } from "@/lib/errors";
import { moneyPoisha } from "@/lib/format";
import { PAY_COMPONENTS, PAYROLL_LINKS, TAX_SLABS } from "@/lib/registers/payroll";
import { useSession } from "@/lib/session";
import { Dialog } from "./Form";
import { CoHead, PrintPreview, SignRow, type PrintData } from "./PrintPreview";
import { Register } from "./Register";
import { Head, Pill } from "./Screen";

interface Payroll {
  id: string;
  payroll_code: string;
  name_en: string;
  is_active: boolean;
}
interface Cycle {
  id: string;
  cycle_code: string;
  cycle_kind: string;
  name_en: string;
  is_active: boolean;
}
interface Calendar {
  id: string;
  period_key: string;
}
interface Run {
  id: string;
  run_no: string;
  status: string;
  attempt_no: number;
  employees: number;
  held: number;
  gross_poisha: number;
  deductions_poisha: number;
  net_poisha: number;
  created_by_username: string | null;
  version: string;
  allowed_actions?: string[];
}
interface RunEmp {
  id: string;
  employee_id: string;
  employee_no: string;
  employee_name_en: string;
  designation_short_name: string;
  office_name_en: string;
  gross_poisha: number;
  deductions_poisha: number;
  net_poisha: number;
  held: boolean;
  hold_reason: string | null;
}
interface Slip {
  run_no: string;
  period_key: string;
  employee_no: string;
  employee_name_en: string;
  designation_name_en: string;
  office_name_en: string;
  bank_last4: string | null;
  held: boolean;
  hold_reason: string | null;
  gross_poisha: number;
  deductions_poisha: number;
  net_poisha: number;
  lines: { component_code: string; component_name_en: string; component_kind: string; amount_poisha: number }[];
}

const CYCLES: [string, string][] = [
  ["normal", "Normal"],
  ["off_cycle", "Off-cycle"],
  ["bonus", "Bonus"],
];
const PAGE = 50;
const cap = (s: string) => s.replace(/_/g, " ").replace(/^./, (c) => c.toUpperCase());
const thisMonth = () => new Date().toLocaleDateString("en-CA", { timeZone: "Asia/Dhaka" }).slice(0, 7);
function monthRange(m: string): [string, string] {
  const [y, mo] = m.split("-").map(Number) as [number, number];
  const last = new Date(Date.UTC(y, mo, 0)).getUTCDate();
  return [`${m}-01`, `${m}-${String(last).padStart(2, "0")}`];
}
function stamp(): string {
  const d = new Date();
  return d.toLocaleDateString("en-GB", { timeZone: "Asia/Dhaka" }) + " " + d.toLocaleTimeString("en-GB", { timeZone: "Asia/Dhaka" });
}

function SlipModal({ runId, emp, cycle, onClose }: { runId: string; emp: RunEmp; cycle: string; onClose: () => void }) {
  const { me } = useSession();
  const [slip, setSlip] = useState<Slip | null>(null);
  const [msg, setMsg] = useState("");
  useEffect(() => {
    api<Slip>(`/api/v1/pay-runs/${runId}/payslips/${emp.employee_id}`)
      .then(setSlip)
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [runId, emp.employee_id]);
  return (
    <Dialog
      title="Payslip"
      onClose={onClose}
      wide={false}
      acts={
        <button className="btn" onClick={() => window.print()}>
          Print
        </button>
      }
    >
      {msg ? <p className="muted">{msg}</p> : null}
      {slip ? (
        <div className="paper" id="paper">
          <div className="wm">
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src={CO.logo} alt="" />
          </div>
          <div className="pc">
            <CoHead />
            <div className="rt">Payslip</div>
            Payslip for {slip.period_key} ({cycle})
            <div style={{ margin: "6px 0", color: "#555" }}>
              {slip.employee_name_en} ({slip.employee_no}) · {slip.designation_name_en} · {slip.office_name_en}
              {slip.bank_last4 ? ` · A/C ****${slip.bank_last4}` : ""}
              <br />
              Printed on {stamp()} · Operator ID: {me.user.username} · Run {slip.run_no}
            </div>
            {slip.held ? <p style={{ color: "var(--bad)" }}>Held: {slip.hold_reason}</p> : null}
            <table>
              <tbody>
                {slip.lines
                  .filter((l) => l.component_kind === "earning" || l.component_kind === "deduction")
                  .map((l) => (
                    <tr key={l.component_code}>
                      <td>{l.component_name_en}</td>
                      <td>{l.component_kind === "earning" ? "Earning" : "Deduction"}</td>
                      <td style={{ textAlign: "right" }}>{moneyPoisha(l.amount_poisha)}</td>
                    </tr>
                  ))}
                <tr>
                  <th colSpan={2}>Gross pay</th>
                  <th style={{ textAlign: "right" }}>{moneyPoisha(slip.gross_poisha)}</th>
                </tr>
                <tr>
                  <th colSpan={2}>Deductions</th>
                  <th style={{ textAlign: "right" }}>{moneyPoisha(slip.deductions_poisha)}</th>
                </tr>
                <tr>
                  <th colSpan={2}>Net pay</th>
                  <th style={{ textAlign: "right" }}>{moneyPoisha(slip.net_poisha)}</th>
                </tr>
              </tbody>
            </table>
            <SignRow slots={["Prepared by", "Approved by"]} />
          </div>
        </div>
      ) : null}
    </Dialog>
  );
}

function RunTab() {
  const { can } = useSession();
  const [month, setMonth] = useState(thisMonth);
  const [payrolls, setPayrolls] = useState<Payroll[]>([]);
  const [payroll, setPayroll] = useState("");
  const [cycles, setCycles] = useState<Cycle[]>([]);
  const [kind, setKind] = useState("normal");
  const [cal, setCal] = useState<Calendar | null>(null);
  const [run, setRun] = useState<Run | null>(null);
  const [rows, setRows] = useState<RunEmp[]>([]);
  const [total, setTotal] = useState(0);
  const [page, setPage] = useState(1);
  const [heldOnly, setHeldOnly] = useState(false);
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState("");
  const [tick, setTick] = useState(0);
  const [slip, setSlip] = useState<RunEmp | null>(null);
  const [print, setPrint] = useState<PrintData | null>(null);

  useEffect(() => {
    Promise.all([
      api<Page<Payroll>>("/api/v1/payrolls", { query: { page_size: 50, "f.active.eq": true } }),
      api<Page<Cycle>>("/api/v1/pay-cycles", { query: { page_size: 50, "f.active.eq": true } }),
    ])
      .then(([p, c]) => {
        setPayrolls(p.items);
        setPayroll((x) => x || (p.items[0]?.id ?? ""));
        setCycles(c.items);
      })
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, []);

  const cycle = cycles.find((c) => c.cycle_kind === kind) ?? null;

  // Calendar and run of the chosen month, payroll and cycle.
  useEffect(() => {
    let live = true;
    setRun(null);
    setCal(null);
    if (!cycle || !payroll || !month) return;
    (async () => {
      const cals = await api<Page<Calendar>>("/api/v1/pay-calendars", { query: { "f.cycle.eq": cycle.id, "f.period.eq": month } });
      const c = cals.items[0] ?? null;
      if (!live) return;
      setCal(c);
      if (!c) return;
      const runs = await api<Page<Run>>("/api/v1/pay-runs", { query: { "f.payroll.eq": payroll, "f.calendar.eq": c.id, page_size: 20 } });
      const r = runs.items.find((x) => x.status !== "cancelled") ?? null;
      if (!live || !r) return;
      setRun(await api<Run>(`/api/v1/pay-runs/${r.id}`));
    })().catch((e: unknown) => live && setMsg(readError(e).msg));
    return () => {
      live = false;
    };
  }, [cycle, payroll, month, tick]);

  const loadRows = useCallback(() => {
    if (!run) {
      setRows([]);
      setTotal(0);
      return;
    }
    const query: Record<string, string | number> = { page, page_size: PAGE, sort: "employee_no" };
    if (heldOnly) query["f.held.eq"] = "true";
    api<Page<RunEmp>>(`/api/v1/pay-runs/${run.id}/employees`, { query })
      .then((p) => {
        setRows(p.items);
        setTotal(p.total);
      })
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [run, page, heldOnly]);
  useEffect(loadRows, [loadRows]);

  async function act(fn: () => Promise<string>) {
    setBusy(true);
    setMsg("");
    try {
      setMsg(await fn());
      setPage(1);
      setTick((t) => t + 1);
    } catch (e) {
      setMsg(readError(e).msg);
    } finally {
      setBusy(false);
    }
  }

  const stepRun = (r: Run, step: string) => api<Run>(`/api/v1/pay-runs/${r.id}/${step}`, { method: "POST", body: { version: r.version } });

  const runPayroll = () =>
    act(async () => {
      if (!cycle) throw new Error("No active pay cycle of this kind. Add one under Pay cycles.");
      let c = cal;
      if (!c) {
        const [from, to] = monthRange(month);
        c = await api<Calendar>("/api/v1/pay-calendars", {
          method: "POST",
          body: { cycle_id: cycle.id, period_key: month, period_start: from, period_end: to, pay_date: to },
        });
      }
      let r = run;
      if (!r) r = await api<Run>("/api/v1/pay-runs", { method: "POST", body: { payroll_id: payroll, calendar_id: c.id } });
      if (r.status === "calculated" || r.status === "approved") r = await stepRun(r, "reset");
      const done = await stepRun(r, "calculate");
      return `Calculated ${done.employees} employee(s)${done.held ? `, ${done.held} held` : ""}.`;
    });

  const status = run ? cap(run.status) : "";
  const locked = run?.status === "finalised";
  const pages = Math.max(1, Math.ceil(total / PAGE));
  const cycleName = CYCLES.find(([k]) => k === kind)?.[1] ?? kind;
  const payrollName = payrolls.find((p) => p.id === payroll)?.name_en ?? "";

  return (
    <>
      <div className="q">
        <label>
          Month <input type="month" id="pmonth" value={month} onChange={(e) => setMonth(e.target.value)} />
        </label>
        <label>
          Payroll group{" "}
          <select value={payroll} onChange={(e) => setPayroll(e.target.value)}>
            {payrolls.map((p) => (
              <option key={p.id} value={p.id}>
                {p.name_en}
              </option>
            ))}
          </select>
        </label>
        <label>
          Pay cycle{" "}
          <select value={kind} onChange={(e) => setKind(e.target.value)}>
            {CYCLES.map(([k, t]) => (
              <option key={k} value={k}>
                {t}
              </option>
            ))}
          </select>
        </label>
        <button className="btn pri" disabled={busy || locked || !payroll || !(can("payroll_runs", "create") && can("payroll_runs", "edit"))} onClick={runPayroll}>
          {run && run.status !== "draft" ? "Re-run payroll" : "Run payroll"}
        </button>
        {run && (run.status === "calculated" || run.status === "approved") && can("payroll_runs", "edit") ? (
          <button className="btn" disabled={busy} onClick={() => act(async () => (await stepRun(run, "reset"), "Reset to draft."))}>
            Reset
          </button>
        ) : null}
        {run?.status === "calculated" && can("payroll_runs", "approve") ? (
          <button className="btn pri" disabled={busy} onClick={() => act(async () => (await stepRun(run, "approve"), "Approved."))}>
            Approve
          </button>
        ) : null}
        {run?.status === "finalised" && can("payroll_runs", "approve") ? (
          <button
            className="btn"
            disabled={busy}
            onClick={() =>
              act(async () => {
                const r = await api<{ run_id: string; employees: number }>(`/api/v1/pay-runs/${run.id}/bank-file`, { method: "POST" });
                const res = await fetch(`/api/v1/report-runs/${r.run_id}/file`, { credentials: "include" });
                if (!res.ok) return "The bank file was made; download it from Report Centre > My files.";
                const url = URL.createObjectURL(await res.blob());
                const a = document.createElement("a");
                a.href = url;
                a.download = `bank_file_${run.run_no}.csv`;
                a.click();
                URL.revokeObjectURL(url);
                return `Bank file for ${r.employees} employee(s) downloaded.`;
              })
            }
          >
            Bank file
          </button>
        ) : null}
        {run?.status === "approved" && can("payroll_runs", "approve") ? (
          <button className="btn pri" disabled={busy} onClick={() => act(async () => (await stepRun(run, "finalise"), "Finalised. The run is locked."))}>
            Finalize
          </button>
        ) : null}
      </div>
      <p className="muted">
        Officers and staff run as separate payrolls. A run can be reset and re-run any number of times until it is finalized; a second user
        approves and finalizes it. Once finalized the run is locked.
      </p>
      {msg ? <p className="muted">{msg}</p> : null}
      {run ? (
        <>
          <div className="row" style={{ margin: "8px 0", gap: 8, alignItems: "center", flexWrap: "wrap" }}>
            <b>
              {payrollName} · {cycleName} · {month}
            </b>
            <Pill v={status} />
            <span className="muted">
              Run {run.run_no}
              {run.attempt_no ? ` · re-run ${run.attempt_no}` : ""}
              {run.created_by_username ? ` · by ${run.created_by_username}` : ""}
            </span>
            <label style={{ marginLeft: "auto" }}>
              <input type="checkbox" checked={heldOnly} onChange={(e) => (setHeldOnly(e.target.checked), setPage(1))} /> Held only ({run.held})
            </label>
            <button
              className="btn sm"
              onClick={() =>
                setPrint({
                  title: `Salary sheet ${payrollName} ${month} (${cycleName})`,
                  cols: ["Employee ID", "Employee", "Designation", "Gross", "Deductions", "Net pay"],
                  rows: rows.map((r) => [r.employee_no, r.employee_name_en, r.designation_short_name, moneyPoisha(r.gross_poisha), moneyPoisha(r.deductions_poisha), moneyPoisha(r.net_poisha)]),
                  note: pages > 1 ? `Page ${page} of ${pages}.` : "",
                })
              }
            >
              Print
            </button>
          </div>
          <div className="tw">
            <table>
              <thead>
                <tr>
                  <th>Employee</th>
                  <th>Designation</th>
                  <th className="n">Gross</th>
                  <th className="n">Deductions</th>
                  <th className="n">Net pay</th>
                  <th />
                </tr>
              </thead>
              <tbody>
                {rows.map((r) => (
                  <tr key={r.id}>
                    <td>
                      {r.employee_name_en} <span className="muted">({r.employee_no})</span>
                      {r.held ? (
                        <>
                          {" "}
                          <span className="pill b" title={r.hold_reason ?? ""}>
                            Held
                          </span>
                        </>
                      ) : null}
                    </td>
                    <td>{r.designation_short_name}</td>
                    <td className="n">{moneyPoisha(r.gross_poisha)}</td>
                    <td className="n">{moneyPoisha(r.deductions_poisha)}</td>
                    <td className="n">
                      <b>{moneyPoisha(r.net_poisha)}</b>
                    </td>
                    <td>
                      <button className="btn sm" onClick={() => setSlip(r)}>
                        Payslip
                      </button>
                    </td>
                  </tr>
                ))}
                <tr>
                  <td colSpan={2}>
                    <b>Total ({run.employees})</b>
                  </td>
                  <td className="n">
                    <b>{moneyPoisha(run.gross_poisha)}</b>
                  </td>
                  <td className="n">
                    <b>{moneyPoisha(run.deductions_poisha)}</b>
                  </td>
                  <td className="n">
                    <b>{moneyPoisha(run.net_poisha)}</b>
                  </td>
                  <td />
                </tr>
              </tbody>
            </table>
          </div>
          {pages > 1 ? (
            <div className="acts" style={{ justifyContent: "flex-end", marginTop: 8 }}>
              <button className="btn sm" disabled={page <= 1} onClick={() => setPage((p) => p - 1)}>
                Previous
              </button>
              <span className="muted">
                Page {page} of {pages}
              </span>
              <button className="btn sm" disabled={page >= pages} onClick={() => setPage((p) => p + 1)}>
                Next
              </button>
            </div>
          ) : null}
        </>
      ) : (
        <p className="muted">No run for this month, group and cycle yet. Press Run payroll.</p>
      )}
      {slip && run ? <SlipModal runId={run.id} emp={slip} cycle={cycleName} onClose={() => setSlip(null)} /> : null}
      {print ? <PrintPreview data={print} onClose={() => setPrint(null)} /> : null}
    </>
  );
}

function FormulaCheck() {
  const [formula, setFormula] = useState("");
  const [basic, setBasic] = useState("");
  const [out, setOut] = useState("");
  async function check() {
    setOut("");
    try {
      const r = await api<{ valid: boolean; names?: string[]; message?: string }>("/api/v1/pay-formulas/check", { method: "POST", body: { formula } });
      if (!r.valid) return setOut(r.message ?? "Invalid formula.");
      let text = `Valid. Uses: ${(r.names ?? []).join(", ") || "nothing"}.`;
      if (basic.trim() && (r.names ?? []).every((n) => n === "BASIC")) {
        const t = await api<{ value: number | string }>("/api/v1/pay-formulas/try", { method: "POST", body: { formula, values: { BASIC: Math.round(Number(basic) * 100) } } });
        text += ` With basic Tk ${basic}: ${moneyPoisha(Number(t.value))}.`;
      }
      setOut(text);
    } catch (e) {
      setOut(readError(e).msg);
    }
  }
  return (
    <div className="card" style={{ marginTop: 12 }}>
      <h3>Check a formula</h3>
      <p className="muted">Formulas use component codes (BASIC, HOUSE_RENT ...), variables and ROUND(), FLOOR(), CEIL(), IF(). Amounts are in poisha.</p>
      <div className="q">
        <input style={{ flex: 1, minWidth: 260 }} aria-label="Formula" placeholder="ROUND(BASIC * 45 / 100, 100)" value={formula} onChange={(e) => setFormula(e.target.value)} />
        <input type="number" aria-label="Sample basic (Tk)" placeholder="Sample basic (Tk)" value={basic} onChange={(e) => setBasic(e.target.value)} />
        <button className="btn" disabled={!formula.trim()} onClick={check}>
          Check
        </button>
      </div>
      {out ? <p className="muted">{out}</p> : null}
    </div>
  );
}

export function PayrollPage() {
  const [tab, setTab] = useState("run");
  const tabs: [string, string][] = [
    ["run", "Run payroll"],
    ["comps", "Pay components and rules"],
    ["tax", "Tax slabs"],
  ];
  return (
    <>
      <Head
        t="Payroll"
        sub="Rule based pay components, separate officer and staff runs, re-runs before finalizing."
        acts={PAYROLL_LINKS.filter((l) => l.key !== "pay.comps" && l.key !== "tax.slabs").map((l) => (
          <Link key={l.key} className="btn" href={pageHref("crud:" + l.key)}>
            {l.label}
          </Link>
        ))}
      />
      <div className="card" style={{ marginTop: 12 }}>
        <div className="tabs">
          {tabs.map(([k, t]) => (
            <button key={k} className={`tab ${tab === k ? "on" : ""}`} onClick={() => setTab(k)}>
              {t}
            </button>
          ))}
        </div>
        {tab === "run" ? <RunTab /> : null}
        {tab === "comps" ? (
          <>
            <Register key="pay.comps" def={PAY_COMPONENTS} />
            <FormulaCheck />
          </>
        ) : null}
        {tab === "tax" ? <Register key="tax.slabs" def={TAX_SLABS} /> : null}
      </div>
    </>
  );
}
