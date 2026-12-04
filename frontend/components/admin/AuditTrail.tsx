"use client";

// Audit Trail (auditPage() in the design): every insert, update and status change written
// by the database triggers, plus sign-in attempts and NID / E-TIN reveals. Read only.

import { useEffect, useState } from "react";
import { api, type Page } from "@/lib/api";
import { readError } from "@/lib/errors";
import { fmtTs } from "@/lib/format";
import { Head, Pill } from "../Screen";

type Tab = "log" | "logins" | "reveals";
type R = Record<string, unknown>;

const TABS: [Tab, string, string, string][] = [
  ["log", "Data changes", "/api/v1/audit/log", "-occurred_at"],
  ["logins", "Sign-in attempts", "/api/v1/audit/login-attempts", "-attempted_at"],
  ["reveals", "NID / E-TIN reveals", "/api/v1/audit/sensitive-reveals", "-revealed_at"],
];

const tableLabel = (t: unknown) => String(t ?? "").replace(/^(hr|audit)\./, "").replace(/_/g, " ");
const PAGE = 50;

export function AuditTrailPage() {
  const [tab, setTab] = useState<Tab>("log");
  const [q, setQ] = useState("");
  const [from, setFrom] = useState("");
  const [to, setTo] = useState("");
  const [page, setPage] = useState(1);
  const [data, setData] = useState<Page<R> | null>(null);
  const [err, setErr] = useState("");

  useEffect(() => {
    const found = TABS.find((t) => t[0] === tab) ?? (TABS[0] as (typeof TABS)[number]);
    const [, , url, sort] = found;
    const dateField = tab === "log" ? "occurred_at" : tab === "logins" ? "attempted_at" : "revealed_at";
    const query: Record<string, string | number> = { q: q.trim(), sort, page, page_size: PAGE };
    if (from && to) query[`f.${dateField}.between`] = `${from},${to}`;
    else if (from) query[`f.${dateField}.ge`] = from;
    else if (to) query[`f.${dateField}.le`] = to;
    let alive = true;
    const t = window.setTimeout(() => {
      api<Page<R>>(url, { query })
        .then((p) => {
          if (alive) {
            setData(p);
            setErr("");
          }
        })
        .catch((e: unknown) => alive && setErr(readError(e).msg));
    }, 250);
    return () => {
      alive = false;
      window.clearTimeout(t);
    };
  }, [tab, q, from, to, page]);

  const rows = data?.items ?? [];
  const pages = data ? Math.max(1, Math.ceil(data.total / PAGE)) : 1;

  return (
    <>
      <Head t="Audit Trail" sub="Every sign-in, insert, update, approval and setting change is recorded. Entries cannot be changed." />
      <div className="card" style={{ marginTop: 12 }}>
        <div className="tabs">
          {TABS.map(([k, t]) => (
            <button key={k} className={`tab ${tab === k ? "on" : ""}`} onClick={() => { setTab(k); setPage(1); setData(null); }}>
              {t}
            </button>
          ))}
        </div>
        <div className="q">
          <input placeholder="Filter log" value={q} onChange={(e) => { setQ(e.target.value); setPage(1); }} style={{ flex: 1, minWidth: 200 }} aria-label="Filter log" />
          <label>
            From <input type="date" value={from} onChange={(e) => { setFrom(e.target.value); setPage(1); }} />
          </label>
          <label>
            To <input type="date" value={to} onChange={(e) => { setTo(e.target.value); setPage(1); }} />
          </label>
        </div>
        <div className="sp8" />
        {err ? <p style={{ color: "var(--bad)" }}>{err}</p> : null}
        <div className="tw">
          <table>
            <thead>
              {tab === "log" ? (
                <tr>
                  <th>Time</th>
                  <th>Operator ID</th>
                  <th>Action</th>
                  <th>Module</th>
                  <th>Detail</th>
                  <th>IP address</th>
                </tr>
              ) : tab === "logins" ? (
                <tr>
                  <th>Time</th>
                  <th>User name tried</th>
                  <th>Result</th>
                  <th>Reason</th>
                  <th>IP address</th>
                </tr>
              ) : (
                <tr>
                  <th>Time</th>
                  <th>User</th>
                  <th>Field</th>
                  <th>Employee</th>
                  <th>Reason</th>
                </tr>
              )}
            </thead>
            <tbody>
              {rows.length ? (
                rows.map((r, i) =>
                  tab === "log" ? (
                    <tr key={i}>
                      <td>{fmtTs(String(r.occurred_at))}</td>
                      <td>{String(r.username ?? "system")}</td>
                      <td>{String(r.action)}</td>
                      <td>{tableLabel(r.table_name)}</td>
                      <td>{((r.changed_columns as string[] | null) ?? []).filter((c) => c !== "updated_at").join(", ")}</td>
                      <td>{String(r.client_ip ?? "")}</td>
                    </tr>
                  ) : tab === "logins" ? (
                    <tr key={i}>
                      <td>{fmtTs(String(r.attempted_at))}</td>
                      <td>{String(r.username_tried ?? "")}</td>
                      <td>
                        <Pill v={r.success ? "Success" : "Rejected"} />
                      </td>
                      <td>{String(r.reason ?? "")}</td>
                      <td>{String(r.client_ip ?? "")}</td>
                    </tr>
                  ) : (
                    <tr key={i}>
                      <td>{fmtTs(String(r.revealed_at))}</td>
                      <td>{String(r.username ?? r.user_id ?? "")}</td>
                      <td>{String(r.field_name ?? "")}</td>
                      <td>{String(r.employee_no ?? r.employee_id ?? "")}</td>
                      <td>{String(r.reason ?? "")}</td>
                    </tr>
                  ),
                )
              ) : (
                <tr>
                  <td colSpan={6} className="muted">
                    {data ? "No entries match." : "Loading…"}
                  </td>
                </tr>
              )}
            </tbody>
          </table>
        </div>
        {pages > 1 ? (
          <div className="row" style={{ justifyContent: "flex-end", gap: 8, marginTop: 10 }}>
            <button className="btn sm" disabled={page <= 1} onClick={() => setPage(page - 1)}>
              ‹ Previous
            </button>
            <span className="muted">
              Page {page} of {pages}
            </span>
            <button className="btn sm" disabled={page >= pages} onClick={() => setPage(page + 1)}>
              Next ›
            </button>
          </div>
        ) : null}
      </div>
    </>
  );
}
