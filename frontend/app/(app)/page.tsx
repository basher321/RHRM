"use client";

import { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { api, countOf, type LookupRow, type Page } from "@/lib/api";
import { useCompany, pageHref } from "@/lib/company";
import { addYears, firstName, fmtD, fmtTs, greeting, initials, todayIso } from "@/lib/format";
import { useSession } from "@/lib/session";
import { Icon, type IconName } from "@/components/Icon";

const COLS = ["var(--c1)", "var(--c2)", "var(--c3)", "var(--c4)", "var(--c5)"];

interface EmpRow {
  id: string;
  employee_no: string;
  name_en: string;
  designation_short_name: string | null;
  office_name_en: string | null;
  prl_start_date: string | null;
}
interface InboxRow {
  id: string;
  resource_code: string;
  action: string;
  maker_username: string | null;
  created_at: string;
}
interface AuditRow {
  username: string | null;
  table_name: string;
  action: string;
  occurred_at: string;
}

interface Data {
  total: number;
  active: number | null;
  joined: number;
  prl: Page<EmpRow> | null;
  inbox: Page<InboxRow> | null;
  cls: [string, number][];
  bands: [string, number][];
  des: [string, number][];
  audit: AuditRow[] | null;
}

function Donut({ items }: { items: [string, number][] }) {
  const tot = items.reduce((a, x) => a + x[1], 0) || 1;
  const R = 42;
  const C = 2 * Math.PI * R;
  let off = 0;
  return (
    <svg viewBox="0 0 120 120" className="donut" role="img" aria-label="Employees by class">
      <circle cx="60" cy="60" r={R} fill="none" stroke="var(--border)" strokeWidth="16" />
      {items.map((x, i) => {
        const len = (x[1] / tot) * C;
        const el = (
          <circle
            key={x[0]}
            cx="60"
            cy="60"
            r={R}
            fill="none"
            stroke={COLS[i % 5]}
            strokeWidth="16"
            strokeDasharray={`${len} ${C - len}`}
            strokeDashoffset={-off}
            transform="rotate(-90 60 60)"
          />
        );
        off += len;
        return el;
      })}
      <text x="60" y="60" textAnchor="middle" className="dn">
        {tot}
      </text>
      <text x="60" y="74" textAnchor="middle" className="dl">
        employees
      </text>
    </svg>
  );
}

async function load(canAudit: boolean): Promise<Data> {
  const today = todayIso();
  const yr = today.slice(0, 4);
  const emp = "/api/v1/employees";
  const [classes, designations, statuses] = await Promise.all([
    api<LookupRow[]>("/api/v1/lookups/employee_classes"),
    api<LookupRow[]>("/api/v1/lookups/designations"),
    api<LookupRow[]>("/api/v1/lookups/employment_statuses"),
  ]);
  const employed = statuses.find((s) => s.code === "employed");
  const bandDefs: [string, number, number][] = [
    ["0-5", 0, 5],
    ["5-10", 5, 10],
    ["10-15", 10, 15],
    ["15-20", 15, 20],
    ["20-25", 20, 25],
    ["25+", 25, 99],
  ];
  // Tenure band [a, b) years -> joining date in (today - b, today - a].
  const bandQ = (a: number, b: number) => ({
    "f.joining_date.between": `${addYears(today, -b)},${addYears(today, -a)}`,
  });
  const safe = <T,>(p: Promise<T>): Promise<T | null> => p.catch(() => null);
  const [total, active, joined, prl, inbox, cls, bands, des, audit] = await Promise.all([
    countOf(emp),
    employed ? countOf(emp, { "f.status.eq": employed.id }) : Promise.resolve(null),
    countOf(emp, { "f.joining_date.ge": `${yr}-01-01` }),
    safe(
      api<Page<EmpRow>>(emp, {
        query: { "f.prl_start_date.between": `${today},${addYears(today, 1)}`, sort: "prl_start_date", page_size: 5 },
      }),
    ),
    safe(api<Page<InboxRow>>("/api/v1/approvals/inbox", { query: { page_size: 5 } })),
    Promise.all(classes.map(async (c) => [c.name_en, await countOf(emp, { "f.class.eq": c.id })] as [string, number])),
    Promise.all(bandDefs.map(async ([l, a, b]) => [l, await countOf(emp, bandQ(a, b))] as [string, number])),
    Promise.all(
      designations.map(
        async (d) => [String(d.extra.short_name ?? d.name_en), await countOf(emp, { "f.designation.eq": d.id })] as [string, number],
      ),
    ),
    canAudit ? safe(api<Page<AuditRow>>("/api/v1/audit/log", { query: { page_size: 6 } }).then((p) => p.items)) : Promise.resolve(null),
  ]);
  const byCount = (a: [string, number], b: [string, number]) => b[1] - a[1];
  return {
    total,
    active,
    joined,
    prl,
    inbox,
    cls: cls.filter((x) => x[1] > 0).sort(byCount),
    bands,
    des: des.filter((x) => x[1] > 0).sort(byCount).slice(0, 6),
    audit,
  };
}

export default function Dashboard() {
  const CO = useCompany();
  const { me, can, isAdmin } = useSession();
  const router = useRouter();
  const [d, setD] = useState<Data | null>(null);
  const [err, setErr] = useState("");
  const canAudit = can("audit_trail", "view");

  useEffect(() => {
    load(canAudit)
      .then(setD)
      .catch((e: unknown) => setErr(e instanceof Error ? e.message : "Could not load the dashboard."));
  }, [canAudit]);

  const yr = todayIso().slice(0, 4);
  const go = (p: string) => router.push(pageHref(p));
  const tile = (cl: string, icn: IconName, t: string, sub: string, p: string) => (
    <button className="qa" onClick={() => go(p)}>
      <span className={`qi ${cl}`}>
        <Icon n={icn} />
      </span>
      <b>{t}</b>
      <small>{sub}</small>
    </button>
  );
  const dash = (v: number | null | undefined) => (d ? (v ?? "—") : "…");
  const jm = Math.max(1, ...(d?.bands ?? []).map((b) => b[1]));
  const prl = d?.prl?.items ?? [];
  const inbox = d?.inbox?.items ?? [];

  return (
    <>
      <div className="head hello">
        <div>
          <h1>
            {greeting()}, {firstName(me.user.display_name)}
          </h1>
          <p>What is happening across {CO.short} today.</p>
        </div>
        <span className="pill o">{d?.active ?? d?.total ?? 0} employees active</span>
      </div>
      {err ? (
        <div className="card" style={{ marginTop: 12 }}>
          <p style={{ color: "var(--bad)" }}>{err}</p>
        </div>
      ) : null}
      <div className="grid kpis">
        {tile("t1", "plus", "Add employee", "Open the registration form", "crud:emp.emp")}
        {tile("t2", "wallet", "Run payroll", "Officers and staff, this month", "payroll")}
        {tile("t3", "search", "Find an employee", "Type a name or ID, see everything", "e360")}
        {tile("t4", "chart", "Reports", "Standard and ad hoc reports", "reports")}
      </div>
      <div className="grid kpis">
        <div className="card kpi">
          <small>Employees on record</small>
          <b>{dash(d?.total)}</b>
          <span className="dlt">+{d?.joined ?? 0}</span>
          <em>joined in {yr}</em>
        </div>
        <div className="card kpi">
          <small>Starting PRL in 12 months</small>
          <b>{dash(d?.prl?.total)}</b>
          <span className="dlt w">{prl[0]?.prl_start_date ? fmtD(prl[0].prl_start_date) : "none"}</span>
          <em>next PRL start</em>
        </div>
        <div className="card kpi">
          <small>Monthly net payroll</small>
          <b>—</b>
          <span className="dlt">{d?.active ?? 0}</span>
          <em>employees, payroll screen comes later</em>
        </div>
        <div className="card kpi">
          <small>Waiting for approval</small>
          <b>{dash(d?.inbox?.total)}</b>
          <span className={`dlt ${d?.inbox?.total ? "w" : ""}`}>{d?.inbox?.total ?? 0}</span>
          <em>in my approval inbox</em>
        </div>
      </div>
      <div className="grid two">
        <div className="card">
          <div className="head">
            <h3>Employees by class</h3>
          </div>
          <div className="row" style={{ marginTop: 12, gap: 20, flexWrap: "nowrap" }}>
            <Donut items={(d?.cls ?? []).slice(0, 5)} />
            <div style={{ flex: 1, minWidth: 0 }}>
              {(d?.cls ?? []).slice(0, 5).map((x, i) => (
                <div className="lg-i" key={x[0]}>
                  <i style={{ background: COLS[i % 5] }} />
                  {x[0]}
                  <b>{x[1]}</b>
                </div>
              ))}
            </div>
          </div>
        </div>
        <div className="card">
          <div className="head">
            <h3>Years of service</h3>
          </div>
          <svg viewBox="0 0 320 140" style={{ width: "100%", marginTop: 10 }} role="img" aria-label="Employees by years of service">
            {(d?.bands ?? []).map((b, i) => {
              const h = (b[1] / jm) * 86;
              return (
                <g key={b[0]}>
                  <rect x={14 + i * 50} y={110 - h} width="34" height={Math.max(h, 2)} rx="8" fill="var(--accent)" opacity={0.45 + (0.55 * b[1]) / jm} />
                  <text x={31 + i * 50} y={104 - h} textAnchor="middle" className="tx">
                    {b[1]}
                  </text>
                  <text x={31 + i * 50} y="128" textAnchor="middle" className="tx">
                    {b[0]}
                  </text>
                </g>
              );
            })}
          </svg>
        </div>
      </div>
      <div className="grid two">
        <div className="card">
          <div className="head">
            <div>
              <h3>Waiting for approval</h3>
              <p>Requests from other users that you can approve.</p>
            </div>
          </div>
          <div style={{ marginTop: 8 }}>
            {inbox.length ? (
              inbox.map((x) => (
                <div className="ap" key={x.id}>
                  <div>
                    <b>
                      {x.resource_code.replace(/_/g, " ")} · {x.action}
                    </b>
                    <small>
                      {x.maker_username ?? ""} · {fmtTs(x.created_at)}
                    </small>
                  </div>
                </div>
              ))
            ) : (
              <p className="muted">Nothing is waiting.</p>
            )}
          </div>
        </div>
        <div className="card">
          <div className="head">
            <div>
              <h3>Upcoming PRL</h3>
              <p>Next 12 months, by PRL start date.</p>
            </div>
            <button className="btn sm" onClick={() => go("crud:sup.prl")}>
              PRL sanction
            </button>
          </div>
          <div style={{ marginTop: 8 }}>
            {prl.length ? (
              prl.map((e) => (
                <div className="ap" key={e.id}>
                  <span className="av" style={{ cursor: "default" }}>
                    {initials(e.name_en)}
                  </span>
                  <div>
                    <b>{e.name_en}</b>
                    <small>
                      {e.designation_short_name ?? ""} · {e.office_name_en ?? ""}
                    </small>
                  </div>
                  <span className="pill w">{fmtD(e.prl_start_date)}</span>
                </div>
              ))
            ) : (
              <p className="muted">No PRL starts in the next 12 months.</p>
            )}
          </div>
        </div>
      </div>
      <div className="grid two">
        <div className="card">
          <div className="head">
            <h3>Top designations</h3>
          </div>
          {(d?.des ?? []).map(([k, v]) => (
            <div className="bar" key={k}>
              <span>{k}</span>
              <i style={{ width: `${(v / (d?.des[0]?.[1] ?? 1)) * 100}%` }} />
              <b>{v}</b>
            </div>
          ))}
        </div>
        <div className="card">
          <div className="head">
            <h3>Recent activity</h3>
            {isAdmin && canAudit ? (
              <button className="btn sm" onClick={() => go("audit")}>
                Audit trail
              </button>
            ) : null}
          </div>
          {d?.audit ? (
            <ul className="tl" style={{ marginTop: 6 }}>
              {d.audit.map((a, i) => (
                <li key={i}>
                  <i />
                  <div>
                    {a.action} · {a.table_name}
                    <small>
                      {fmtTs(a.occurred_at)} · {a.username ?? "system"}
                    </small>
                  </div>
                </li>
              ))}
            </ul>
          ) : (
            <p className="muted" style={{ marginTop: 8 }}>
              {canAudit ? "…" : "Your role cannot see the audit trail."}
            </p>
          )}
        </div>
      </div>
    </>
  );
}
