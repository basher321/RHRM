"use client";

// One register screen of the design (crud() + table() + modal()), driven by a RegisterDef:
// list with keyword search, "+ Add condition" filters, sortable columns and paging; New,
// View and Edit in the side drawer; status actions (Issue, Release, Join, Cancel...) that
// ask for their own fields; Pin to my menu; Print / Export preview.
// Records are never deleted: the design's Delete becomes a Cancel / Deactivate action.

import { useCallback, useEffect, useMemo, useState, type ReactNode } from "react";
import { api, upload, type Page, type Query } from "@/lib/api";
import { readError } from "@/lib/errors";
import { fmtD, moneyPoisha } from "@/lib/format";
import { useFieldHelp } from "@/lib/fieldHelp";
import { designHelp } from "@/lib/designHelp";
import { lookupLabel, useLookup, type LookupName } from "@/lib/lookups";
import { togglePin, usePins } from "@/lib/pins";
import { useSession } from "@/lib/session";
import { Drawer, EmployeePick, Fld, Grid, LookupSelect, Sec, Show } from "./Form";
import { PrintPreview, type PrintData } from "./PrintPreview";
import { Head, Pill } from "./Screen";
import Link from "next/link";
import { pageHref } from "@/lib/company";

export type Row = Record<string, unknown>;

export type FieldType = "text" | "date" | "number" | "money" | "x100" | "bool" | "area" | "select" | "lookup" | "employee" | "month" | "list" | "numlist" | "photo";

export interface FieldDef {
  k: string;
  t: string;
  type?: FieldType;
  req?: boolean;
  opts?: (string | [string, string])[];
  lookup?: LookupName;
  /** Row key holding the display text of a lookup / employee value. */
  disp?: string;
  help?: string;
  sec?: string;
  wide?: boolean;
  /** Sent on create (default true) / editable on edit (default true). */
  create?: boolean;
  edit?: boolean;
  /** Only shown in the view drawer. */
  viewOnly?: boolean;
  min?: number;
  max?: number;
  /** Read-only value taken from a chosen record (e.g. the employee's designation): GET
   * url(id) of the value of field `from`, then the dotted `path` in the answer. Never sent. */
  auto?: { from: string; path: string; url?: (id: string) => string };
  /** Shown read-only in the New / Edit form too (a value set by a later step); never sent. */
  show?: boolean;
  /** Select options that are stored as another value (two design options, one stored code). */
  sendAs?: Record<string, string>;
  /** type "photo": the image is stored as a document of the employee in field employeeKey,
   * then its id is saved in this field (PATCH) after the record is saved. */
  upload?: { employeeKey: string; title: string };
  /** Stored value = entered number x scale (e.g. Overtime Hours stored in minutes: 60). */
  scale?: number;
}

export interface ColDef {
  t: string;
  k: string;
  kind?: "date" | "money" | "num";
  sort?: string;
  fmt?: (r: Row) => ReactNode;
}

export interface CondDef {
  t: string;
  f: string;
  type: "text" | "date" | "uuid" | "int" | "money";
  lookup?: LookupName;
  opts?: (string | [string, string])[];
}

export interface ActionDef {
  label: string;
  /** POST {url}/{id}/{path}; body {version, ...asked fields}. */
  path: string;
  when: (r: Row) => boolean;
  /** Permission action on the register's resource. */
  perm: "create" | "edit" | "approve";
  ask?: FieldDef[];
  pri?: boolean;
  bad?: boolean;
  /** Show this text from the answer instead of closing (e.g. a device key shown once). */
  result?: (answer: Row) => string;
}

/** A page-level operation in the header (e.g. "Process attendance"): a form posted to url. */
export interface ToolDef {
  label: string;
  /** Target URL, or a function of the form values (keys used in the path go in pathKeys). */
  url: string | ((vals: Record<string, string>) => string);
  pathKeys?: string[];
  /** Values always sent. */
  fixed?: Record<string, unknown>;
  perm: "create" | "edit" | "approve";
  ask: FieldDef[];
  /** Text shown after success, built from the answer. */
  done?: (answer: Row) => string;
}

export interface RegisterDef {
  key: string;
  title: string;
  sub: string;
  /** Extra text of the design's subtitle after "N of M records." (Employee Register only). */
  designSub?: string;
  url: string;
  resource: string;
  cols: ColDef[];
  conds: CondDef[];
  fields: FieldDef[];
  actions?: ActionDef[];
  editable?: (r: Row) => boolean;
  status?: (r: Row) => string;
  search?: string;
  noCreate?: boolean;
  /** POST new records here instead of url (e.g. a correction request from a daily list). */
  createUrl?: string;
  /** Header buttons for page-level operations. */
  tools?: ToolDef[];
  /** Header links to related screens (crud keys). */
  links?: { label: string; key: string }[];
  /** Extra fixed query (e.g. a pre-set filter). */
  base?: Query;
  /** Extra blocks in the view drawer. */
  viewExtra?: (r: Row) => ReactNode;
  /** List filter fields that point to an employee (Employee 360 shows those rows). */
  emp?: string[];
  /** Header of the status column (default "Status"). */
  statusTitle?: string;
  /** Label of the view button (default "View"; the Employee Register says "Profile"). */
  viewLabel?: string;
  /** Own drawers instead of the generic ones (Employee Register). */
  custom?: {
    renderNew?: (close: () => void, saved: () => void) => ReactNode;
    renderView?: (row: Row, close: () => void) => ReactNode;
    renderEdit?: (row: Row, close: () => void, saved: () => void) => ReactNode;
  };
}

const OPS: [string, string][] = [
  ["contains", "contains"],
  ["eq", "="],
  ["ne", "≠"],
  ["lt", "<"],
  ["gt", ">"],
  ["like", "wildcard (*)"],
  ["is_null", "is empty"],
  ["not_null", "is not empty"],
];
const OPS_BY: Record<CondDef["type"], string[]> = {
  text: ["contains", "eq", "ne", "like", "is_null", "not_null"],
  date: ["eq", "ne", "lt", "gt", "is_null", "not_null"],
  int: ["eq", "ne", "lt", "gt", "is_null", "not_null"],
  money: ["eq", "ne", "lt", "gt", "is_null", "not_null"],
  uuid: ["eq", "ne", "is_null", "not_null"],
};

interface Cond {
  f: string;
  op: string;
  v: string;
}

const PAGE_SIZE = 25;
const cap = (s: string) => s.replace(/_/g, " ").replace(/^./, (c) => c.toUpperCase());
export const statusText = (r: Row) => (typeof r.status === "string" ? cap(r.status) : "");

function optPairs(opts: (string | [string, string])[] | undefined): [string, string][] {
  return (opts ?? []).map((o) => (Array.isArray(o) ? o : [o, o]));
}

export function cell(c: ColDef, r: Row): ReactNode {
  if (c.fmt) return c.fmt(r);
  const v = r[c.k];
  if (v === null || v === undefined) return "";
  if (c.kind === "date") return fmtD(String(v));
  if (c.kind === "money") return moneyPoisha(Number(v));
  return String(v);
}

export function cellText(c: ColDef, r: Row): string {
  const v = cell(c, r);
  return typeof v === "string" || typeof v === "number" ? String(v) : String(r[c.k] ?? "");
}

/** Form value (text) of a row field. */
function initial(f: FieldDef, r: Row | null): string {
  const v = r?.[f.k];
  if (v === null || v === undefined) return "";
  if (f.type === "money" || f.type === "x100") return String(Number(v) / 100);
  if (f.scale) return String(Number(v) / f.scale);
  if (Array.isArray(v)) return v.join(", ");
  return String(v);
}

/** The design's default help text of a field (helpOf() in the design file). */
function helpFor(f: FieldDef): string {
  const kind = f.type === "select" || f.type === "lookup" || f.type === "bool" ? "select" : f.type === "date" || f.type === "month" ? "date" : f.type === "number" || f.type === "money" || f.type === "x100" ? "number" : "text";
  return designHelp(f.t, kind, f.type === "money", !!f.req);
}

/** Value at a dotted path ("posting.office_name_en") of an answer. */
function pathOf(obj: unknown, path: string): string {
  let v: unknown = obj;
  for (const part of path.split(".")) v = v && typeof v === "object" ? (v as Record<string, unknown>)[part] : undefined;
  if (v === null || v === undefined) return "";
  return Array.isArray(v) ? v.join(", ") : String(v);
}

/** JSON value of a form field. */
function convert(f: FieldDef, s: string): unknown {
  if (s === "") return null;
  if (f.sendAs?.[s]) return f.sendAs[s];
  if (f.type === "photo") return null;
  if (f.scale) return Math.round(Number(s) * f.scale);
  if (f.type === "number") return Number(s);
  if (f.type === "money" || f.type === "x100") return Math.round(Number(s) * 100);
  if (f.type === "bool") return s === "true";
  if (f.type === "list" || f.type === "numlist") {
    const items = s.split(",").map((x) => x.trim()).filter(Boolean);
    return items.length ? (f.type === "numlist" ? items.map(Number) : items) : null;
  }
  return s;
}

function chosenFile(k: string): File | null {
  const el = typeof document !== "undefined" ? (document.getElementById("f_" + k) as HTMLInputElement | null) : null;
  return el?.files?.[0] ?? null;
}

export function FieldInput({
  f,
  v,
  label,
  set,
  err,
  ro,
}: {
  f: FieldDef;
  v: string;
  label: string;
  set: (v: string, label?: string) => void;
  err?: string;
  ro?: boolean;
}) {
  const id = "f_" + f.k;
  const bad = !!err;
  let input: ReactNode;
  if (f.type === "lookup" && f.lookup) {
    input = <LookupSelect id={id} name={f.lookup} value={v} disabled={ro} bad={bad} onChange={(x, l) => set(x, l)} />;
  } else if (f.type === "employee") {
    input = <EmployeePick id={id} value={v} label={label} disabled={ro} bad={bad} onChange={(x, l) => set(x, l)} />;
  } else if (f.type === "bool") {
    input = (
      <select id={id} value={v} disabled={ro} className={bad ? "bad" : ""} onChange={(e) => set(e.target.value)}>
        <option value="">Select…</option>
        <option value="true">Yes</option>
        <option value="false">No</option>
      </select>
    );
  } else if (f.type === "select") {
    input = (
      <select id={id} value={v} disabled={ro} className={bad ? "bad" : ""} onChange={(e) => set(e.target.value)}>
        <option value="">Select…</option>
        {optPairs(f.opts).map(([val, t]) => (
          <option key={val} value={val}>
            {t}
          </option>
        ))}
      </select>
    );
  } else if (f.type === "photo") {
    input = (
      <>
        <input id={id} type="file" accept="image/png,image/jpeg" disabled={ro} onChange={(e) => set(e.target.files?.[0] ? "file" : "", e.target.files?.[0]?.name)} />
        {v && v !== "file" ? <small>A photo is attached.</small> : null}
      </>
    );
  } else if (f.type === "area") {
    input = <textarea id={id} rows={2} value={v} disabled={ro} className={bad ? "bad" : ""} onChange={(e) => set(e.target.value)} />;
  } else {
    const type = f.type === "date" ? "date" : f.type === "month" ? "month" : f.type === "number" || f.type === "money" || f.type === "x100" ? "number" : "text";
    input = (
      <input
        id={id}
        type={type}
        value={v}
        disabled={ro}
        min={f.min}
        max={f.max}
        step={f.type === "money" || f.type === "x100" ? "0.01" : undefined}
        className={bad ? "bad" : ""}
        onChange={(e) => set(e.target.value)}
      />
    );
  }
  return (
    <Fld label={f.t} req={f.req} help={f.help ?? helpFor(f)} err={err} wide={f.wide || f.type === "area"} htmlFor={id}>
      {input}
    </Fld>
  );
}

/** A form of FieldDefs (formBody() in the design). */
export function FieldForm({
  fields,
  vals,
  labels,
  errs,
  set,
  ro,
  screen,
}: {
  fields: FieldDef[];
  vals: Record<string, string>;
  labels: Record<string, string>;
  errs: Record<string, string>;
  set: (k: string, v: string, label?: string) => void;
  ro?: (f: FieldDef) => boolean;
  /** Screen code for the help texts kept in the database (Setup > Field help). */
  screen?: string;
}) {
  const help = useFieldHelp(screen);
  return (
    <Grid>
      {fields.map((f) => (
        <FieldBlock key={f.k} f={f}>
          <FieldInput
            f={help[f.k] ? { ...f, help: help[f.k] } : f}
            v={vals[f.k] ?? ""}
            label={labels[f.k] ?? ""}
            err={errs[f.k]}
            ro={ro?.(f)}
            set={(v, l) => set(f.k, v, l)}
          />
        </FieldBlock>
      ))}
    </Grid>
  );
}

function FieldBlock({ f, children }: { f: FieldDef; children: ReactNode }) {
  return (
    <>
      {f.sec ? <Sec t={f.sec} /> : null}
      {children}
    </>
  );
}

function displayOf(f: FieldDef, r: Row): ReactNode {
  if (f.disp) return String(r[f.disp] ?? "");
  const v = r[f.k];
  if (v === null || v === undefined) return "";
  if (f.type === "date") return fmtD(String(v));
  if (f.type === "money") return moneyPoisha(Number(v));
  if (f.type === "x100") return (Number(v) / 100).toFixed(2);
  if (f.type === "bool") return v === true || v === "true" ? "Yes" : "No";
  if (f.type === "photo") return "Attached";
  if (Array.isArray(v)) return v.join(", ");
  if (f.type === "select") return optPairs(f.opts).find(([val]) => val === String(v))?.[1] ?? String(v);
  return String(v);
}

type Mode = { kind: "new" } | { kind: "edit"; row: Row } | { kind: "view"; row: Row } | { kind: "act"; row: Row; a: ActionDef };

function CondRow({ defs, c, set, del }: { defs: CondDef[]; c: Cond; set: (c: Cond) => void; del: () => void }) {
  const d = defs.find((x) => x.f === c.f) ?? defs[0];
  const lk = useLookup(d?.lookup);
  if (!d) return null;
  const ops = OPS.filter(([o]) => OPS_BY[d.type].includes(o));
  const noVal = c.op === "is_null" || c.op === "not_null";
  return (
    <div className="cond">
      <select aria-label="Field" value={c.f} onChange={(e) => {
        const nd = defs.find((x) => x.f === e.target.value);
        set({ f: e.target.value, op: nd ? OPS_BY[nd.type][0] ?? "eq" : "eq", v: "" });
      }}>
        {defs.map((x) => (
          <option key={x.f} value={x.f}>
            {x.t}
          </option>
        ))}
      </select>
      <select aria-label="Operator" value={c.op} onChange={(e) => set({ ...c, op: e.target.value })}>
        {ops.map(([o, t]) => (
          <option key={o} value={o}>
            {t}
          </option>
        ))}
      </select>
      {d.lookup || d.opts ? (
        <select aria-label="Value" value={c.v} disabled={noVal} onChange={(e) => set({ ...c, v: e.target.value })}>
          <option value="">Select…</option>
          {d.lookup
            ? lk.map((r) => (
                <option key={r.id} value={r.id}>
                  {lookupLabel(d.lookup as string, r)}
                </option>
              ))
            : optPairs(d.opts).map(([v, t]) => (
                <option key={v} value={v}>
                  {t}
                </option>
              ))}
        </select>
      ) : (
        <input
          aria-label="Value"
          type={d.type === "date" ? "date" : d.type === "int" || d.type === "money" ? "number" : "text"}
          placeholder="value"
          value={c.v}
          disabled={noVal}
          onChange={(e) => set({ ...c, v: e.target.value })}
        />
      )}
      <button className="btn sm" aria-label="Remove" onClick={del}>
        ✕
      </button>
    </div>
  );
}

function condQuery(defs: CondDef[], conds: Cond[]): Query {
  const q: Query = {};
  for (const c of conds) {
    const d = defs.find((x) => x.f === c.f);
    if (!d) continue;
    const noVal = c.op === "is_null" || c.op === "not_null";
    if (!noVal && c.v.trim() === "") continue;
    const v = d.type === "money" && !noVal ? String(Math.round(Number(c.v) * 100)) : c.v.trim();
    q[`f.${c.f}.${c.op}`] = noVal ? "true" : v;
  }
  return q;
}

export function Register({ def }: { def: RegisterDef }) {
  const { can } = useSession();
  const pins = usePins();
  const [q, setQ] = useState("");
  const [conds, setConds] = useState<Cond[]>([]);
  const [sort, setSort] = useState("");
  const [page, setPage] = useState(1);
  const [data, setData] = useState<Page<Row> | null>(null);
  const [err, setErr] = useState("");
  const [mode, setMode] = useState<Mode | null>(null);
  const [print, setPrint] = useState<PrintData | null>(null);
  const [tick, setTick] = useState(0);
  const [tool, setTool] = useState<ToolDef | null>(null);

  const query = useMemo<Query>(
    () => ({ ...def.base, q: q.trim(), sort: sort || undefined, ...condQuery(def.conds, conds) }),
    [def.base, def.conds, q, sort, conds],
  );

  useEffect(() => {
    let alive = true;
    const t = window.setTimeout(() => {
      api<Page<Row>>(def.url, { query: { ...query, page, page_size: PAGE_SIZE } })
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
  }, [def.url, query, page, tick]);

  const reload = useCallback(() => setTick((x) => x + 1), []);
  const rows = data?.items ?? [];
  const pages = data ? Math.max(1, Math.ceil(data.total / PAGE_SIZE)) : 1;
  const status = def.status ?? statusText;
  const canCreate = !def.noCreate && can(def.resource, "create");
  const editable = def.editable ?? ((r: Row) => r.status === undefined || r.status === "draft");

  async function openPrint() {
    try {
      const p = await api<Page<Row>>(def.url, { query: { ...query, page: 1, page_size: 200 } });
      setPrint({
        title: def.title,
        cols: ["SL", ...def.cols.map((c) => c.t), def.statusTitle ?? "Status"],
        rows: p.items.map((r, i) => [String(i + 1), ...def.cols.map((c) => cellText(c, r)), status(r)]),
        note: p.total > p.items.length ? `Showing the first ${p.items.length} of ${p.total} records; narrow the search to print the rest.` : undefined,
      });
    } catch (e) {
      setErr(readError(e).msg);
    }
  }

  function sortBy(f: string) {
    setSort(sort === f ? "-" + f : f);
    setPage(1);
  }

  return (
    <>
      <Head
        t={def.title}
        sub={data ? `${rows.length} of ${data.total} records.${def.designSub ? " " + def.designSub : ""}` : "Loading…"}
        acts={
          <>
            {(def.links ?? []).map((l) => (
              <Link key={l.key} className="btn" href={pageHref("crud:" + l.key)}>
                {l.label}
              </Link>
            ))}
            {(def.tools ?? []).map((t) => (
              <button key={t.label} className="btn" disabled={!can(def.resource, t.perm)} onClick={() => setTool(t)}>
                {t.label}
              </button>
            ))}
            <button className="btn" onClick={() => togglePin(def.key)}>
              {pins.includes(def.key) ? "★ Pinned" : "☆ Pin to my menu"}
            </button>
            <button className="btn" onClick={openPrint}>
              Print / Export
            </button>
            {def.noCreate ? null : (
              <button
                className="btn pri"
                disabled={!canCreate}
                title={canCreate ? undefined : "Your role cannot insert here"}
                onClick={() => setMode({ kind: "new" })}
              >
                + New
              </button>
            )}
          </>
        }
      />
      <div className="card" style={{ marginTop: 12 }}>
        <div className="q">
          <input
            placeholder="Search all fields (full text)"
            value={q}
            onChange={(e) => {
              setQ(e.target.value);
              setPage(1);
            }}
            style={{ flex: 1, minWidth: 200 }}
            aria-label="Search"
          />
          {def.conds.length ? (
            <button
              className="btn"
              onClick={() => {
                const d = def.conds[0] as CondDef;
                setConds([...conds, { f: d.f, op: OPS_BY[d.type][0] ?? "eq", v: "" }]);
              }}
            >
              + Add condition
            </button>
          ) : null}
        </div>
        <div>
          {conds.map((c, i) => (
            <CondRow
              key={i}
              defs={def.conds}
              c={c}
              set={(n) => {
                setConds(conds.map((x, j) => (j === i ? n : x)));
                setPage(1);
              }}
              del={() => setConds(conds.filter((_, j) => j !== i))}
            />
          ))}
        </div>
        <div className="sp8" />
        {err ? <p style={{ color: "var(--bad)" }}>{err}</p> : null}
        <div className="tw">
          <table>
            <thead>
              <tr>
                {def.cols.map((c) => {
                  const on = c.sort && (sort === c.sort || sort === "-" + c.sort);
                  return (
                    <th
                      key={c.t}
                      className={c.kind === "money" || c.kind === "num" ? "n" : ""}
                      onClick={c.sort ? () => sortBy(c.sort as string) : undefined}
                      style={c.sort ? { cursor: "pointer" } : undefined}
                    >
                      {c.t}
                      {on ? (sort.startsWith("-") ? " ▼" : " ▲") : ""}
                    </th>
                  );
                })}
                <th>{def.statusTitle ?? "Status"}</th>
                <th />
              </tr>
            </thead>
            <tbody>
              {rows.length ? (
                rows.map((r, i) => (
                  <tr key={String(r.id ?? i)}>
                    {def.cols.map((c) => (
                      <td key={c.t} className={c.kind === "money" || c.kind === "num" ? "n" : ""}>
                        {cell(c, r)}
                      </td>
                    ))}
                    <td>{status(r) ? <Pill v={status(r)} /> : null}</td>
                    <td style={{ textAlign: "right", whiteSpace: "nowrap" }}>
                      <button className="btn sm" onClick={() => setMode({ kind: "view", row: r })}>
                        {def.viewLabel ?? "View"}
                      </button>{" "}
                      {def.custom?.renderEdit || def.fields.some((f) => f.edit !== false && !f.viewOnly) ? (
                        <>
                          <button
                            className="btn sm"
                            disabled={!editable(r) || !can(def.resource, "edit")}
                            onClick={() => setMode({ kind: "edit", row: r })}
                          >
                            Edit
                          </button>{" "}
                        </>
                      ) : null}
                      {(def.actions ?? [])
                        .filter((a) => a.when(r))
                        .map((a) => (
                          <span key={a.path}>
                            <button
                              className={`btn sm${a.pri ? " pri" : ""}${a.bad ? " bad" : ""}`}
                              disabled={!can(def.resource, a.perm)}
                              onClick={() => setMode({ kind: "act", row: r, a })}
                            >
                              {a.label}
                            </button>{" "}
                          </span>
                        ))}
                    </td>
                  </tr>
                ))
              ) : (
                <tr>
                  <td colSpan={def.cols.length + 2} className="muted">
                    {data ? "No records match." : "Loading…"}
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
      {mode?.kind === "view" ? (
        def.custom?.renderView ? (
          def.custom.renderView(mode.row, () => setMode(null))
        ) : (
          <ViewDrawer def={def} row={mode.row} onClose={() => setMode(null)} />
        )
      ) : null}
      {mode?.kind === "new" && def.custom?.renderNew
        ? def.custom.renderNew(() => setMode(null), () => {
            setMode(null);
            reload();
          })
        : null}
      {mode?.kind === "edit" && def.custom?.renderEdit
        ? def.custom.renderEdit(mode.row, () => setMode(null), () => {
            setMode(null);
            reload();
          })
        : null}
      {(mode?.kind === "new" && !def.custom?.renderNew) || (mode?.kind === "edit" && !def.custom?.renderEdit) ? (
        <EditDrawer
          def={def}
          row={mode?.kind === "edit" ? mode.row : null}
          onClose={() => setMode(null)}
          onSaved={() => {
            setMode(null);
            reload();
          }}
        />
      ) : null}
      {mode?.kind === "act" ? (
        <ActionDrawer
          def={def}
          row={mode.row}
          a={mode.a}
          onClose={() => setMode(null)}
          onDone={() => {
            setMode(null);
            reload();
          }}
        />
      ) : null}
      {print ? <PrintPreview data={print} onClose={() => setPrint(null)} /> : null}
      {tool ? <ToolDrawer t={tool} onClose={() => setTool(null)} onDone={reload} /> : null}
    </>
  );
}

function ViewDrawer({ def, row, onClose }: { def: RegisterDef; row: Row; onClose: () => void }) {
  const status = (def.status ?? statusText)(row);
  return (
    <Drawer title={def.title} onClose={onClose}>
      <Grid>
        {def.fields.map((f) => (
          <FieldBlock key={f.k} f={f}>
            <Show label={f.t} v={displayOf(f, row)} wide={f.wide || f.type === "area"} />
          </FieldBlock>
        ))}
        {status ? <Show label="Status" v={<Pill v={status} />} /> : null}
        {typeof row.cancel_reason === "string" && row.cancel_reason ? <Show label="Reason" v={row.cancel_reason} wide /> : null}
      </Grid>
      {def.viewExtra?.(row)}
    </Drawer>
  );
}

function EditDrawer({ def, row, onClose, onSaved }: { def: RegisterDef; row: Row | null; onClose: () => void; onSaved: () => void }) {
  const fields = useMemo(() => def.fields.filter((f) => !f.viewOnly && (row ? true : f.create !== false)), [def.fields, row]);
  const start = useMemo(() => Object.fromEntries(fields.map((f) => [f.k, initial(f, row)])), [fields, row]);
  const [vals, setVals] = useState<Record<string, string>>(start);
  const [labels, setLabels] = useState<Record<string, string>>(() =>
    Object.fromEntries(fields.filter((f) => f.disp).map((f) => [f.k, String(row?.[f.disp as string] ?? "")])),
  );
  const [errs, setErrs] = useState<Record<string, string>>({});
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);
  const autoVals = useAutoValues(fields, vals, row);

  async function save() {
    const missing: Record<string, string> = {};
    for (const f of fields) if (f.req && !f.auto && !f.show && !(vals[f.k] ?? "").trim() && !(row && f.edit === false)) missing[f.k] = "Required.";
    if (Object.keys(missing).length) {
      setErrs(missing);
      setMsg("Please fill the required fields.");
      return;
    }
    setSaving(true);
    try {
      if (row) {
        const body: Record<string, unknown> = { version: row.version };
        for (const f of fields) if (!f.auto && !f.show && f.edit !== false && vals[f.k] !== start[f.k]) body[f.k] = convert(f, vals[f.k] ?? "");
        if (Object.keys(body).length === 1 && !fields.some((f) => f.type === "photo" && chosenFile(f.k))) {
          onClose();
          return;
        }
        const saved = await api<Row>(`${def.url}/${String(row.id)}`, { method: "PATCH", body });
        await savePhotos(def, fields, saved ?? row);
      } else {
        const body: Record<string, unknown> = {};
        for (const f of fields) {
          if (f.auto || f.show) continue;
          const v = convert(f, vals[f.k] ?? "");
          if (v !== null) body[f.k] = v;
        }
        const saved = await api<Row>(def.createUrl ?? def.url, { method: "POST", body });
        if (saved) await savePhotos(def, fields, saved);
      }
      onSaved();
    } catch (e) {
      const r = readError(e);
      setErrs(r.fields);
      setMsg(r.msg);
    } finally {
      setSaving(false);
    }
  }

  return (
    <Drawer title={`${row ? "Edit" : "New"} ${def.title}`} onClose={onClose} onSubmit={save} saving={saving} err={msg}>
      <FieldForm
        fields={fields}
        vals={{ ...vals, ...autoVals }}
        labels={labels}
        errs={errs}
        screen={def.key}
        ro={(f) => !!f.auto || !!f.show || (!!row && f.edit === false)}
        set={(k, v, l) => {
          setVals((s) => ({ ...s, [k]: v }));
          if (l !== undefined) setLabels((s) => ({ ...s, [k]: l }));
        }}
      />
    </Drawer>
  );
}

/** Uploads the photos chosen in the form as documents of the record's employee and saves
 * their ids on the record. */
async function savePhotos(def: RegisterDef, fields: FieldDef[], saved: Row): Promise<void> {
  let current = saved;
  for (const f of fields) {
    const file = f.type === "photo" && f.upload ? chosenFile(f.k) : null;
    if (!file || !f.upload) continue;
    const employee = String(current[f.upload.employeeKey] ?? "");
    if (!employee) continue;
    const form = new FormData();
    form.append("file", file);
    form.append("doc_kind", "other");
    form.append("title", f.upload.title);
    const doc = await upload<{ id: string }>(`/api/v1/employees/${employee}/documents`, form);
    current = await api<Row>(`${def.url}/${String(current.id)}`, { method: "PATCH", body: { version: current.version, [f.k]: doc.id } });
  }
}

/** Values of the auto fields: from the record chosen in their `from` field (fetched), or
 * from the row being edited while that choice is unchanged. */
function useAutoValues(fields: FieldDef[], vals: Record<string, string>, row: Row | null): Record<string, string> {
  const autos = fields.filter((f) => f.auto);
  const sources = [...new Set(autos.map((f) => `${f.auto?.from}|${vals[f.auto?.from ?? ""] ?? ""}`))].join(",");
  const [fetched, setFetched] = useState<Record<string, unknown>>({});
  useEffect(() => {
    let alive = true;
    for (const f of autos) {
      const a = f.auto;
      if (!a) continue;
      const id = vals[a.from] ?? "";
      const url = a.url ? a.url(id) : `/api/v1/employees/${id}`;
      if (!id || url in fetched) continue;
      api<unknown>(url)
        .then((x) => alive && setFetched((s) => ({ ...s, [url]: x })))
        .catch(() => alive && setFetched((s) => ({ ...s, [url]: null })));
    }
    return () => {
      alive = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sources]);
  const out: Record<string, string> = {};
  for (const f of autos) {
    const a = f.auto;
    if (!a) continue;
    const id = vals[a.from] ?? "";
    const url = a.url ? a.url(id) : `/api/v1/employees/${id}`;
    let v = "";
    if (!id) v = "";
    else if (url in fetched) v = pathOf(fetched[url], a.path);
    else v = row && String(row[a.from] ?? "") === id ? String(row[f.disp ?? f.k] ?? "") : "";
    out[f.k] = v !== "" && (f.type === "money" || f.type === "x100") ? String(Number(v) / 100) : v;
  }
  return out;
}

function ActionDrawer({ def, row, a, onClose, onDone }: { def: RegisterDef; row: Row; a: ActionDef; onClose: () => void; onDone: () => void }) {
  const fields = a.ask ?? [];
  const [vals, setVals] = useState<Record<string, string>>({});
  const [labels, setLabels] = useState<Record<string, string>>({});
  const [errs, setErrs] = useState<Record<string, string>>({});
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);
  const who = [row.employee_name_en, row.candidate_name_en, row.order_no].filter(Boolean).map(String).join(" · ");
  const [shown, setShown] = useState("");

  async function go() {
    const missing: Record<string, string> = {};
    for (const f of fields) if (f.req && !(vals[f.k] ?? "").trim()) missing[f.k] = "Required.";
    if (Object.keys(missing).length) {
      setErrs(missing);
      setMsg("Please fill the required fields.");
      return;
    }
    setSaving(true);
    try {
      const body: Record<string, unknown> = { version: row.version };
      for (const f of fields) {
        const v = convert(f, vals[f.k] ?? "");
        if (v !== null) body[f.k] = v;
      }
      const answer = await api<Row>(`${def.url}/${String(row.id)}/${a.path}`, { method: "POST", body });
      if (a.result) {
        setShown(a.result(answer ?? {}));
        return;
      }
      onDone();
    } catch (e) {
      const r = readError(e);
      setErrs(r.fields);
      setMsg(r.msg);
    } finally {
      setSaving(false);
    }
  }

  return (
    <Drawer title={`${a.label}: ${def.title}`} onClose={shown ? onDone : onClose} onSubmit={shown ? onDone : go} saving={saving} err={msg} submitLabel={shown ? "Close" : a.label}>
      {who ? <p className="muted">{who}</p> : null}
      {shown ? (
        <div className="card" style={{ marginBottom: 10 }}>
          <p>
            <b>{shown}</b>
          </p>
          <p className="muted">Copy it now; it is not shown again.</p>
        </div>
      ) : null}
      {fields.length ? (
        <FieldForm
          fields={fields}
          vals={vals}
          labels={labels}
          errs={errs}
          set={(k, v, l) => {
            setVals((s) => ({ ...s, [k]: v }));
            if (l !== undefined) setLabels((s) => ({ ...s, [k]: l }));
          }}
        />
      ) : (
        <p>Press {a.label} to confirm.</p>
      )}
    </Drawer>
  );
}

function ToolDrawer({ t, onClose, onDone }: { t: ToolDef; onClose: () => void; onDone: () => void }) {
  const [vals, setVals] = useState<Record<string, string>>({});
  const [labels, setLabels] = useState<Record<string, string>>({});
  const [errs, setErrs] = useState<Record<string, string>>({});
  const [msg, setMsg] = useState("");
  const [ok, setOk] = useState("");
  const [saving, setSaving] = useState(false);

  async function go() {
    const missing: Record<string, string> = {};
    for (const f of t.ask) if (f.req && !(vals[f.k] ?? "").trim()) missing[f.k] = "Required.";
    if (Object.keys(missing).length) {
      setErrs(missing);
      setMsg("Please fill the required fields.");
      return;
    }
    setSaving(true);
    setOk("");
    try {
      const body: Record<string, unknown> = { ...t.fixed };
      for (const f of t.ask) {
        if (t.pathKeys?.includes(f.k)) continue;
        const v = convert(f, vals[f.k] ?? "");
        if (v !== null) body[f.k] = v;
      }
      const target = typeof t.url === "function" ? t.url(vals) : t.url;
      const answer = await api<Row>(target, { method: "POST", body });
      setMsg("");
      setErrs({});
      setOk(t.done ? t.done(answer ?? {}) : "Done.");
      onDone();
    } catch (e) {
      const r = readError(e);
      setErrs(r.fields);
      setMsg(r.msg);
    } finally {
      setSaving(false);
    }
  }

  return (
    <Drawer title={t.label} onClose={onClose} onSubmit={go} saving={saving} err={msg} submitLabel={t.label}>
      {ok ? <p className="pill o">{ok}</p> : null}
      <FieldForm
        fields={t.ask}
        vals={vals}
        labels={labels}
        errs={errs}
        set={(k, v, l) => {
          setVals((x) => ({ ...x, [k]: v }));
          if (l !== undefined) setLabels((x) => ({ ...x, [k]: l }));
        }}
      />
    </Drawer>
  );
}
