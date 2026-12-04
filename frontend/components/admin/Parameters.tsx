"use client";

// Parameters (params() in the design): every system parameter in force today, grouped by
// category. A change is a new dated value (the old one stays in history); it may need a
// checker's approval.

import Link from "next/link";
import { useCallback, useEffect, useState } from "react";
import { api, type Page } from "@/lib/api";
import { readError } from "@/lib/errors";
import { fmtD, todayIso } from "@/lib/format";
import { pageHref } from "@/lib/company";
import { SETUP_LINKS } from "@/lib/registers/setup";
import { useSession } from "@/lib/session";
import { Drawer, Fld, Grid, LookupSelect } from "../Form";
import { Head } from "../Screen";

interface Param {
  id: string;
  param_key: string;
  category: string;
  value_type: string;
  param_value: string;
  effective_from: string;
  office_id: string | null;
  office_name_en: string | null;
  description_en: string | null;
  is_editable: boolean;
}

const cap = (s: string) => s.replace(/_/g, " ").replace(/^./, (c) => c.toUpperCase());

function ChangeDrawer({ p, onClose, onSaved }: { p: Param; onClose: () => void; onSaved: (m: string) => void }) {
  const [value, setValue] = useState(p.param_value);
  const [from, setFrom] = useState(todayIso());
  const [office, setOffice] = useState(p.office_id ?? "");
  const [hist, setHist] = useState<Param[]>([]);
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);
  useEffect(() => {
    api<Page<Param>>(`/api/v1/admin/parameters/${encodeURIComponent(p.param_key)}/history`, { query: { page_size: 50 } })
      .then((r) => setHist(r.items))
      .catch(() => setHist([]));
  }, [p.param_key]);
  async function save() {
    setSaving(true);
    setMsg("");
    try {
      const body: Record<string, unknown> = { value, effective_from: from };
      if (office) body.office_id = office;
      const r = await api(`/api/v1/admin/parameters/${encodeURIComponent(p.param_key)}/values`, { method: "POST", body });
      onSaved(r && typeof r === "object" && "approval_request_id" in r ? "Sent for approval." : "Saved.");
    } catch (e) {
      setMsg(readError(e).msg);
    } finally {
      setSaving(false);
    }
  }
  const type = p.value_type === "integer" || p.value_type === "numeric" ? "number" : p.value_type === "date" ? "date" : "text";
  return (
    <Drawer title={cap(p.param_key)} onClose={onClose} onSubmit={p.is_editable ? save : undefined} saving={saving} err={msg}>
      <p className="muted">{p.description_en}</p>
      <Grid>
        <Fld label="New value" req htmlFor="p_val" help={`Type: ${p.value_type}`}>
          {p.value_type === "boolean" ? (
            <select id="p_val" value={value} onChange={(e) => setValue(e.target.value)}>
              <option value="true">Yes</option>
              <option value="false">No</option>
            </select>
          ) : (
            <input id="p_val" type={type} value={value} disabled={!p.is_editable} onChange={(e) => setValue(e.target.value)} />
          )}
        </Fld>
        <Fld label="Effective from" req htmlFor="p_from">
          <input id="p_from" type="date" value={from} onChange={(e) => setFrom(e.target.value)} />
        </Fld>
        <Fld label="Only for office" help="Empty = the whole bank." htmlFor="p_off">
          <LookupSelect id="p_off" name="offices" value={office} onChange={setOffice} />
        </Fld>
      </Grid>
      <div className="sec">History</div>
      <div className="tw">
        <table>
          <thead>
            <tr>
              <th>From</th>
              <th>Value</th>
              <th>Office</th>
            </tr>
          </thead>
          <tbody>
            {hist.map((h) => (
              <tr key={h.id}>
                <td>{fmtD(h.effective_from)}</td>
                <td>{h.param_value}</td>
                <td>{h.office_name_en ?? "Whole bank"}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </Drawer>
  );
}

export function ParametersPage() {
  const { can } = useSession();
  const [rows, setRows] = useState<Param[]>([]);
  const [q, setQ] = useState("");
  const [msg, setMsg] = useState("");
  const [open, setOpen] = useState<Param | null>(null);
  const [tick, setTick] = useState(0);
  const load = useCallback(() => {
    api<Page<Param>>("/api/v1/admin/parameters", { query: { page_size: 200, sort: "category,key", q: q.trim() } })
      .then((p) => setRows(p.items))
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [q]);
  useEffect(() => {
    const t = window.setTimeout(load, 250);
    return () => window.clearTimeout(t);
  }, [load, tick]);

  const cats = [...new Set(rows.map((r) => r.category))];
  return (
    <>
      <Head t="Parameters" sub="Functional and financial settings. A change starts from its effective date; the old value stays in history." />
      <div className="card" style={{ marginTop: 12 }}>
        <input placeholder="Search parameters" value={q} onChange={(e) => setQ(e.target.value)} aria-label="Search parameters" style={{ width: "100%" }} />
        {msg ? <p style={{ color: "var(--muted)" }}>{msg}</p> : null}
      </div>
      <div className="card" style={{ marginTop: 12 }}>
        <h3>Setup lists</h3>
        <p className="muted">Offices, master lists and the other values RAKUB keeps up to date.</p>
        <div className="acts">
          {SETUP_LINKS.map((l) => (
            <Link key={l.key} className="btn" href={pageHref("crud:" + l.key)}>
              {l.label}
            </Link>
          ))}
        </div>
      </div>
      <div className="grid two" style={{ marginTop: 12 }}>
        {cats.map((c) => (
          <div className="card" key={c}>
            <h3>{cap(c)} parameters</h3>
            <div className="tw">
              <table>
                <thead>
                  <tr>
                    <th>Parameter</th>
                    <th>Value</th>
                    <th>From</th>
                    <th />
                  </tr>
                </thead>
                <tbody>
                  {rows
                    .filter((r) => r.category === c)
                    .map((r) => (
                      <tr key={r.id}>
                        <td>
                          <b>{cap(r.param_key)}</b>
                          {r.office_name_en ? ` · ${r.office_name_en}` : ""}
                          <br />
                          <small className="muted">{r.description_en}</small>
                        </td>
                        <td>{r.param_value}</td>
                        <td>{fmtD(r.effective_from)}</td>
                        <td style={{ textAlign: "right" }}>
                          <button className="btn sm" disabled={!r.is_editable || !can("system_parameters", "edit")} onClick={() => setOpen(r)}>
                            Change
                          </button>
                        </td>
                      </tr>
                    ))}
                </tbody>
              </table>
            </div>
          </div>
        ))}
      </div>
      {open ? (
        <ChangeDrawer
          p={open}
          onClose={() => setOpen(null)}
          onSaved={(m) => {
            setOpen(null);
            setMsg(m);
            setTick((x) => x + 1);
          }}
        />
      ) : null}
    </>
  );
}
