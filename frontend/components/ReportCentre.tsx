"use client";

// Report Centre (reports() in the design) on the spec 41 API: standard reports from the
// catalogue (screen, PDF, Excel, Word, HTML or CSV with the date / time / operator stamp),
// the ad hoc designer (dataset, columns, conditions, preview, save, run as a file) and the
// user's own report files (download until they expire).

import { useCallback, useEffect, useState } from "react";
import { api } from "@/lib/api";
import { readError } from "@/lib/errors";
import { fmtD } from "@/lib/format";
import { Dialog, Drawer, EmployeePick, Fld, Grid, LookupSelect, Sec } from "./Form";
import { Head, Pill } from "./Screen";

interface Param {
  name: string;
  type: "date" | "date_range" | "office" | "fiscal_year" | "month" | "employee" | "text";
  required: boolean;
}
interface CatReport {
  report_code: string;
  name_en: string;
  spec_ref: string;
  module_code: string | null;
  parameters: Param[];
  output_formats: string[];
}
interface Group {
  module_code: string | null;
  reports: CatReport[];
}
interface Col {
  name: string;
  label: string;
}
interface ScreenResult {
  columns: Col[];
  rows: Record<string, unknown>[];
  page: number;
  page_size: number;
  total: number;
}
interface Run {
  id: string;
  title: string | null;
  output_format: string;
  status: string;
  error_text: string | null;
  size_bytes: number | null;
  run_at: string;
  expires_at: string | null;
}
interface Dataset {
  dataset_code: string;
  name_en: string;
}
interface DsCol {
  column_name: string;
  label_en: string;
  data_type: string;
}
interface Saved {
  id: string;
  name: string;
  dataset_code: string;
  is_shared: boolean;
  owner_username: string | null;
  definition: { columns?: string[]; filters?: Cond[] };
}
interface Cond {
  column: string;
  op: string;
  value?: string;
}

const FORMATS: [string, string][] = [
  ["screen", "Screen"],
  ["pdf", "PDF"],
  ["xlsx", "Excel"],
  ["docx", "Word"],
  ["html", "HTML"],
  ["csv", "CSV"],
];
const FILE_FORMATS = FORMATS.filter(([f]) => f !== "screen");
const OPS: [string, string][] = [
  ["contains", "contains"],
  ["starts_with", "starts with"],
  ["=", "="],
  ["<>", "≠"],
  ["<", "<"],
  [">", ">"],
  ["is_null", "is empty"],
  ["not_null", "is not empty"],
];
const cap = (s: string) => s.replace(/_/g, " ").replace(/^./, (c) => c.toUpperCase());
const cellText = (name: string, v: unknown): string => {
  if (v === null || v === undefined) return "";
  if (name.endsWith("_poisha") && typeof v === "number") return (v / 100).toLocaleString("en-IN", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
  if (typeof v === "boolean") return v ? "Yes" : "No";
  if (typeof v === "object") return JSON.stringify(v);
  return String(v);
};

/** Downloads a done run's file through the API (cookie session) as a browser download. */
async function download(run: Run): Promise<string> {
  const res = await fetch(`/api/v1/report-runs/${run.id}/file`, { credentials: "include" });
  if (!res.ok) {
    try {
      const j = (await res.json()) as { error?: { message?: string } };
      return j.error?.message ?? `Download failed (${res.status}).`;
    } catch {
      return `Download failed (${res.status}).`;
    }
  }
  const blob = await res.blob();
  const name = /filename="([^"]+)"/.exec(res.headers.get("content-disposition") ?? "")?.[1] ?? `report.${run.output_format}`;
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = name;
  a.click();
  URL.revokeObjectURL(url);
  return "";
}

function ResultTable({ cols, rows }: { cols: Col[]; rows: Record<string, unknown>[] }) {
  return (
    <div className="tw rpt">
      <table>
        <thead>
          <tr>
            <th>SL</th>
            {cols.map((c) => (
              <th key={c.name}>{c.label}</th>
            ))}
          </tr>
        </thead>
        <tbody>
          {rows.map((r, i) => (
            <tr key={i}>
              <td>{i + 1}</td>
              {cols.map((c) => (
                <td key={c.name} className={c.name.endsWith("_poisha") ? "n" : ""}>
                  {cellText(c.name, r[c.name])}
                </td>
              ))}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function ParamInput({ p, v, set, label: shown, setLabel }: { p: Param; v: unknown; set: (v: unknown) => void; label: string; setLabel: (l: string) => void }) {
  const id = "rp_" + p.name;
  const label = cap(p.name) + (p.type === "date_range" ? " (from - to)" : "");
  if (p.type === "office")
    return (
      <Fld label={label} req={p.required} htmlFor={id} help="This office and every office under it.">
        <LookupSelect id={id} name="offices" value={String(v ?? "")} onChange={(x) => set(x)} />
      </Fld>
    );
  if (p.type === "employee")
    return (
      <Fld label={label} req={p.required} htmlFor={id}>
        <EmployeePick id={id} value={String(v ?? "")} label={shown} onChange={(x, l) => (set(x), setLabel(l))} />
      </Fld>
    );
  if (p.type === "date_range") {
    const r = (v as { from?: string; to?: string }) ?? {};
    return (
      <Fld label={label} req={p.required} htmlFor={id}>
        <div className="row" style={{ gap: 6 }}>
          <input id={id} type="date" value={r.from ?? ""} onChange={(e) => set({ ...r, from: e.target.value })} />
          <input type="date" aria-label={`${label} to`} value={r.to ?? ""} onChange={(e) => set({ ...r, to: e.target.value })} />
        </div>
      </Fld>
    );
  }
  const type = p.type === "date" ? "date" : p.type === "month" ? "month" : p.type === "fiscal_year" ? "number" : "text";
  return (
    <Fld label={label} req={p.required} htmlFor={id} help={p.type === "fiscal_year" ? "Start year: 2025 = FY 2025-26." : undefined}>
      <input id={id} type={type} value={String(v ?? "")} onChange={(e) => set(p.type === "fiscal_year" ? Number(e.target.value) || "" : e.target.value)} />
    </Fld>
  );
}

function RunDrawer({ rep, onClose, onQueued }: { rep: CatReport; onClose: () => void; onQueued: (m: string) => void }) {
  const [vals, setVals] = useState<Record<string, unknown>>({});
  const [labels, setLabels] = useState<Record<string, string>>({});
  const [fmt, setFmt] = useState("screen");
  const [email, setEmail] = useState("");
  const [msg, setMsg] = useState("");
  const [busy, setBusy] = useState(false);
  const [result, setResult] = useState<ScreenResult | null>(null);
  const [page, setPage] = useState(1);
  const formats = FORMATS.filter(([f]) => f === "csv" || rep.output_formats.includes(f));

  const run = useCallback(
    async (p: number) => {
      setBusy(true);
      setMsg("");
      const params = Object.fromEntries(Object.entries(vals).filter(([, v]) => v !== "" && v !== undefined));
      try {
        const body: Record<string, unknown> = { params, format: fmt, page: p, page_size: 50 };
        if (fmt !== "screen" && email.trim()) body.email_to = email.split(",").map((x) => x.trim()).filter(Boolean);
        const r = await api<ScreenResult & { run_id: string; status?: string }>(`/api/v1/reports/${rep.report_code}/run`, { method: "POST", body });
        if (fmt === "screen") {
          setResult(r);
          setPage(p);
        } else onQueued(`${rep.name_en}: the ${fmt.toUpperCase()} file is being prepared. It will appear under My files.`);
      } catch (e) {
        setMsg(readError(e).msg);
      } finally {
        setBusy(false);
      }
    },
    [vals, fmt, email, rep, onQueued],
  );

  const pages = result ? Math.max(1, Math.ceil(result.total / result.page_size)) : 1;
  return (
    <>
      <Drawer title={rep.name_en} onClose={onClose} onSubmit={() => run(1)} saving={busy} err={msg} submitLabel={fmt === "screen" ? "Show" : "Prepare file"}>
        <p className="muted">
          {rep.spec_ref} · {rep.report_code}
        </p>
        <Grid>
          {rep.parameters.map((p) => (
            <ParamInput
              key={p.name}
              p={p}
              v={vals[p.name]}
              set={(v) => setVals((s) => ({ ...s, [p.name]: v }))}
              label={labels[p.name] ?? ""}
              setLabel={(l) => setLabels((s) => ({ ...s, [p.name]: l }))}
            />
          ))}
          <Fld label="Output" htmlFor="rp_fmt">
            <select id="rp_fmt" value={fmt} onChange={(e) => setFmt(e.target.value)}>
              {formats.map(([f, t]) => (
                <option key={f} value={f}>
                  {t}
                </option>
              ))}
            </select>
          </Fld>
          {fmt !== "screen" ? (
            <Fld label="Also e-mail to (optional)" htmlFor="rp_mail" help="Bank addresses only, comma separated.">
              <input id="rp_mail" value={email} onChange={(e) => setEmail(e.target.value)} />
            </Fld>
          ) : null}
        </Grid>
      </Drawer>
      {result ? (
        <Dialog
          wide
          title={`${rep.name_en} (${result.total})`}
          onClose={() => setResult(null)}
          acts={
            pages > 1 ? (
              <>
                <button className="btn sm" disabled={busy || page <= 1} onClick={() => run(page - 1)}>
                  Previous
                </button>
                <span className="muted">
                  Page {page} of {pages}
                </span>
                <button className="btn sm" disabled={busy || page >= pages} onClick={() => run(page + 1)}>
                  Next
                </button>
              </>
            ) : null
          }
        >
          <ResultTable cols={result.columns} rows={result.rows} />
        </Dialog>
      ) : null}
    </>
  );
}

function StandardTab({ onQueued }: { onQueued: (m: string) => void }) {
  const [groups, setGroups] = useState<Group[]>([]);
  const [q, setQ] = useState("");
  const [open, setOpen] = useState<CatReport | null>(null);
  const [msg, setMsg] = useState("");
  useEffect(() => {
    api<Group[]>("/api/v1/reports/catalogue")
      .then(setGroups)
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, []);
  const needle = q.trim().toLowerCase();
  return (
    <>
      <input placeholder="Search reports" aria-label="Search reports" value={q} onChange={(e) => setQ(e.target.value)} style={{ width: "100%", marginBottom: 10 }} />
      {msg ? <p className="muted">{msg}</p> : null}
      {groups.map((g) => {
        const reps = g.reports.filter((r) => !needle || r.name_en.toLowerCase().includes(needle) || r.spec_ref.toLowerCase().includes(needle));
        if (!reps.length) return null;
        return (
          <div key={g.module_code ?? "other"}>
            <Sec t={g.module_code ?? "Other"} />
            <div className="grid kpis">
              {reps.map((r) => (
                <button key={r.report_code} className="card btn" style={{ textAlign: "left" }} onClick={() => setOpen(r)}>
                  <b>{r.name_en}</b>
                  <br />
                  <span className="muted">{r.spec_ref}</span>
                </button>
              ))}
            </div>
          </div>
        );
      })}
      {open ? (
        <RunDrawer
          rep={open}
          onClose={() => setOpen(null)}
          onQueued={(m) => {
            setOpen(null);
            onQueued(m);
          }}
        />
      ) : null}
    </>
  );
}

function AdhocTab({ onQueued }: { onQueued: (m: string) => void }) {
  const [sets, setSets] = useState<Dataset[]>([]);
  const [ds, setDs] = useState("");
  const [cols, setCols] = useState<DsCol[]>([]);
  const [pick, setPick] = useState<string[]>([]);
  const [conds, setConds] = useState<Cond[]>([]);
  const [preview, setPreview] = useState<{ columns: Col[]; rows: Record<string, unknown>[]; row_count: number; truncated: boolean } | null>(null);
  const [saved, setSaved] = useState<Saved[]>([]);
  const [name, setName] = useState("");
  const [shared, setShared] = useState(false);
  const [fmt, setFmt] = useState("xlsx");
  const [msg, setMsg] = useState("");
  const [tick, setTick] = useState(0);

  useEffect(() => {
    api<Dataset[]>("/api/v1/adhoc/datasets")
      .then((d) => {
        setSets(d);
        setDs((x) => x || (d[0]?.dataset_code ?? ""));
      })
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, []);
  useEffect(() => {
    api<Saved[]>("/api/v1/adhoc/saved")
      .then(setSaved)
      .catch(() => setSaved([]));
  }, [tick]);
  useEffect(() => {
    if (!ds) return;
    api<DsCol[]>(`/api/v1/adhoc/datasets/${ds}/columns`)
      .then((c) => {
        setCols(c);
        setPick((p) => (p.length && p.every((x) => c.some((y) => y.column_name === x)) ? p : c.slice(0, 5).map((x) => x.column_name)));
      })
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [ds]);

  const definition = () => ({
    columns: pick,
    filters: conds.filter((c) => c.column).map((c) => (c.op === "is_null" || c.op === "not_null" ? { column: c.column, op: c.op } : c)),
  });
  async function act(fn: () => Promise<string>) {
    setMsg("");
    try {
      setMsg(await fn());
    } catch (e) {
      setMsg(readError(e).msg);
    }
  }
  const run = () =>
    act(async () => {
      await api("/api/v1/adhoc/run", { method: "POST", body: { dataset_code: ds, definition: definition(), format: fmt } });
      onQueued(`Ad hoc report: the ${fmt.toUpperCase()} file is being prepared.`);
      return "";
    });

  return (
    <>
      <p className="muted">HR staff can design a report without IT help. Pick a source, tick columns, add conditions, then preview.</p>
      <div className="q">
        <label>
          Source{" "}
          <select value={ds} onChange={(e) => (setDs(e.target.value), setConds([]), setPreview(null))}>
            {sets.map((s) => (
              <option key={s.dataset_code} value={s.dataset_code}>
                {s.name_en}
              </option>
            ))}
          </select>
        </label>
      </div>
      <div className="row" style={{ margin: "8px 0", flexWrap: "wrap", gap: 10 }}>
        {cols.map((c) => (
          <label key={c.column_name} className="row">
            <input
              type="checkbox"
              checked={pick.includes(c.column_name)}
              onChange={(e) => setPick((p) => (e.target.checked ? [...p, c.column_name] : p.filter((x) => x !== c.column_name)))}
            />{" "}
            {c.label_en}
          </label>
        ))}
      </div>
      {conds.map((c, i) => (
        <div className="q" key={i} style={{ marginBottom: 6 }}>
          <select aria-label="Field" value={c.column} onChange={(e) => setConds((s) => s.map((x, j) => (j === i ? { ...x, column: e.target.value } : x)))}>
            <option value="">Field…</option>
            {cols.map((col) => (
              <option key={col.column_name} value={col.column_name}>
                {col.label_en}
              </option>
            ))}
          </select>
          <select aria-label="Condition" value={c.op} onChange={(e) => setConds((s) => s.map((x, j) => (j === i ? { ...x, op: e.target.value } : x)))}>
            {OPS.map(([o, t]) => (
              <option key={o} value={o}>
                {t}
              </option>
            ))}
          </select>
          {c.op !== "is_null" && c.op !== "not_null" ? (
            <input aria-label="Value" value={c.value ?? ""} onChange={(e) => setConds((s) => s.map((x, j) => (j === i ? { ...x, value: e.target.value } : x)))} />
          ) : null}
          <button className="btn sm" onClick={() => setConds((s) => s.filter((_, j) => j !== i))}>
            Remove
          </button>
        </div>
      ))}
      <div className="row" style={{ marginTop: 8, gap: 8, flexWrap: "wrap" }}>
        <button className="btn" onClick={() => setConds((s) => [...s, { column: "", op: "contains", value: "" }])}>
          + Add condition
        </button>
        <button
          className="btn pri"
          disabled={!pick.length}
          onClick={() =>
            act(async () => {
              setPreview(await api("/api/v1/adhoc/preview", { method: "POST", body: { dataset_code: ds, definition: definition() } }));
              return "";
            })
          }
        >
          Preview report
        </button>
        <select aria-label="File format" value={fmt} onChange={(e) => setFmt(e.target.value)}>
          {FILE_FORMATS.map(([f, t]) => (
            <option key={f} value={f}>
              {t}
            </option>
          ))}
        </select>
        <button className="btn" disabled={!pick.length} onClick={run}>
          Prepare file
        </button>
      </div>
      {msg ? <p className="muted">{msg}</p> : null}
      {preview ? (
        <>
          <p className="muted">
            {preview.row_count} row(s){preview.truncated ? " (limited)" : ""}; the first {preview.rows.length} are shown.
          </p>
          <ResultTable cols={preview.columns} rows={preview.rows} />
        </>
      ) : null}
      <Sec t="Saved reports" />
      <div className="q">
        <input placeholder="Name for this report" aria-label="Report name" value={name} onChange={(e) => setName(e.target.value)} />
        <label className="row">
          <input type="checkbox" checked={shared} onChange={(e) => setShared(e.target.checked)} /> Share with others who can see the data
        </label>
        <button
          className="btn"
          disabled={!name.trim() || !pick.length}
          onClick={() =>
            act(async () => {
              await api("/api/v1/adhoc/saved", { method: "POST", body: { name: name.trim(), dataset_code: ds, definition: definition(), is_shared: shared } });
              setName("");
              setTick((t) => t + 1);
              return "Saved.";
            })
          }
        >
          Save
        </button>
      </div>
      <div className="tw" style={{ marginTop: 8 }}>
        <table>
          <thead>
            <tr>
              <th>Report</th>
              <th>Source</th>
              <th>Owner</th>
              <th>Shared</th>
              <th />
            </tr>
          </thead>
          <tbody>
            {saved.map((s) => (
              <tr key={s.id}>
                <td>{s.name}</td>
                <td>{sets.find((x) => x.dataset_code === s.dataset_code)?.name_en ?? s.dataset_code}</td>
                <td>{s.owner_username ?? ""}</td>
                <td>{s.is_shared ? "Yes" : "No"}</td>
                <td>
                  <button
                    className="btn sm"
                    onClick={() => {
                      setDs(s.dataset_code);
                      setPick(s.definition.columns ?? []);
                      setConds((s.definition.filters ?? []).map((f) => ({ ...f, value: f.value ?? "" })));
                    }}
                  >
                    Open
                  </button>{" "}
                  <button
                    className="btn sm"
                    onClick={() =>
                      act(async () => {
                        await api(`/api/v1/adhoc/saved/${s.id}/run`, { method: "POST", body: { format: fmt } });
                        onQueued(`${s.name}: the ${fmt.toUpperCase()} file is being prepared.`);
                        return "";
                      })
                    }
                  >
                    Run as {fmt.toUpperCase()}
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  );
}

function FilesTab({ tick }: { tick: number }) {
  const [runs, setRuns] = useState<Run[]>([]);
  const [msg, setMsg] = useState("");
  const [again, setAgain] = useState(0);
  useEffect(() => {
    api<{ items: Run[] }>("/api/v1/report-runs", { query: { limit: 100 } })
      .then((r) => setRuns(r.items.filter((x) => x.output_format !== "screen")))
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [tick, again]);
  // Refresh while files are being prepared.
  useEffect(() => {
    if (!runs.some((r) => r.status === "queued" || r.status === "running")) return;
    const t = window.setTimeout(() => setAgain((x) => x + 1), 3000);
    return () => window.clearTimeout(t);
  }, [runs]);
  return (
    <>
      {msg ? <p className="muted">{msg}</p> : null}
      <div className="tw">
        <table>
          <thead>
            <tr>
              <th>Report</th>
              <th>Format</th>
              <th>Requested</th>
              <th>Status</th>
              <th>Size</th>
              <th>Available until</th>
              <th />
            </tr>
          </thead>
          <tbody>
            {runs.map((r) => (
              <tr key={r.id}>
                <td>{r.title ?? ""}</td>
                <td>{r.output_format.toUpperCase()}</td>
                <td>{new Date(r.run_at).toLocaleString("en-GB", { timeZone: "Asia/Dhaka" })}</td>
                <td title={r.error_text ?? ""}>
                  <Pill v={cap(r.status)} />
                  {r.error_text ? <span className="muted"> {r.error_text}</span> : null}
                </td>
                <td>{r.size_bytes ? `${Math.max(1, Math.round(r.size_bytes / 1024))} KB` : ""}</td>
                <td>{r.expires_at ? fmtD(r.expires_at) : ""}</td>
                <td>
                  {r.status === "done" ? (
                    <button className="btn sm" onClick={async () => setMsg(await download(r))}>
                      Download
                    </button>
                  ) : null}
                </td>
              </tr>
            ))}
            {runs.length === 0 ? (
              <tr>
                <td colSpan={7} className="muted">
                  No report files yet.
                </td>
              </tr>
            ) : null}
          </tbody>
        </table>
      </div>
    </>
  );
}

export function ReportCentre() {
  const [tab, setTab] = useState("std");
  const [note, setNote] = useState("");
  const [tick, setTick] = useState(0);
  const queued = (m: string) => {
    setNote(m);
    setTick((t) => t + 1);
  };
  const tabs: [string, string][] = [
    ["std", "Standard reports"],
    ["ad", "Ad hoc designer"],
    ["files", "My files"],
  ];
  return (
    <>
      <Head t="Report Centre" sub="Standard reports and an ad hoc report designer." />
      <div className="card" style={{ marginTop: 12 }}>
        <div className="tabs">
          {tabs.map(([k, t]) => (
            <button key={k} className={`tab ${tab === k ? "on" : ""}`} onClick={() => setTab(k)}>
              {t}
            </button>
          ))}
        </div>
        {note ? (
          <p className="muted">
            {note}{" "}
            {tab !== "files" ? (
              <button className="btn sm" onClick={() => setTab("files")}>
                My files
              </button>
            ) : null}
          </p>
        ) : null}
        {tab === "std" ? <StandardTab onQueued={queued} /> : null}
        {tab === "ad" ? <AdhocTab onQueued={queued} /> : null}
        {tab === "files" ? <FilesTab tick={tick} /> : null}
      </div>
    </>
  );
}
