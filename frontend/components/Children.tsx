"use client";

// Child rows of a record, shown inside its view drawer (nominees of a declaration, items of
// a training calendar, candidates of a promotion cycle, lines of a PF chart or TA bill).
// Lists GET /api/v1/registers/{key}?f.parent.eq={parent}; "+ Add" and "Edit" use the same
// field list; row actions POST {key}/{id}/{path}.

import { useCallback, useEffect, useState } from "react";
import { api, type Page } from "@/lib/api";
import { readError } from "@/lib/errors";
import { useSession } from "@/lib/session";
import { cell, FieldForm, type ActionDef, type ColDef, type FieldDef, type Row } from "./Register";
import { Pill } from "./Screen";

export interface ChildDef {
  key: string;
  title: string;
  resource: string;
  /** Column holding the parent id on create. */
  parentField: string;
  cols: ColDef[];
  fields?: FieldDef[];
  actions?: ActionDef[];
  status?: (r: Row) => string;
  /** Non-register APIs: list here (array or page), POST to createUrl, PATCH patchUrl(id). */
  url?: string;
  createUrl?: string;
  patchUrl?: (id: string) => string;
  /** Permission needed for + Add (default "create"). */
  addPerm?: string;
}

type Form = { row: Row | null; a?: ActionDef } | null;

const toText = (f: FieldDef, v: unknown) =>
  v === null || v === undefined ? "" : f.type === "money" || f.type === "x100" ? String(Number(v) / 100) : String(v);

function toValue(f: FieldDef, s: string): unknown {
  if (s === "") return null;
  if (f.type === "number") return Number(s);
  if (f.type === "money" || f.type === "x100") return Math.round(Number(s) * 100);
  if (f.type === "bool") return s === "true";
  return s;
}

export function Children({ def, parent, locked }: { def: ChildDef; parent: string; locked?: boolean }) {
  const { can } = useSession();
  const [rows, setRows] = useState<Row[] | null>(null);
  const [err, setErr] = useState("");
  const [form, setForm] = useState<Form>(null);
  const url = def.url ?? `/api/v1/registers/${def.key}`;

  const load = useCallback(() => {
    const q = def.url ? undefined : { query: { "f.parent.eq": parent, page_size: 200 } };
    api<Page<Row> | Row[]>(url, q)
      .then((p) => {
        setRows(Array.isArray(p) ? p : p.items);
        setErr("");
      })
      .catch((e: unknown) => setErr(readError(e).msg));
  }, [url, parent, def.url]);

  useEffect(load, [load]);

  const fields = form?.a ? (form.a.ask ?? []) : (def.fields ?? []);
  return (
    <div className="card" style={{ marginTop: 12 }}>
      <div className="row" style={{ justifyContent: "space-between" }}>
        <h3>{def.title}</h3>
        {def.fields?.length && !locked ? (
          <button className="btn sm pri" disabled={!can(def.resource, def.addPerm ?? "create")} onClick={() => setForm({ row: null })}>
            + Add
          </button>
        ) : null}
      </div>
      {err ? <p className="er">{err}</p> : null}
      <div className="tw">
        <table>
          <thead>
            <tr>
              {def.cols.map((c) => (
                <th key={c.t} className={c.kind === "money" || c.kind === "num" ? "n" : ""}>
                  {c.t}
                </th>
              ))}
              {def.status ? <th>Status</th> : null}
              <th />
            </tr>
          </thead>
          <tbody>
            {rows?.length ? (
              rows.map((r) => (
                <tr key={String(r.id)}>
                  {def.cols.map((c) => (
                    <td key={c.t} className={c.kind === "money" || c.kind === "num" ? "n" : ""}>
                      {cell(c, r)}
                    </td>
                  ))}
                  {def.status ? <td>{def.status(r) ? <Pill v={def.status(r)} /> : null}</td> : null}
                  <td style={{ textAlign: "right", whiteSpace: "nowrap" }}>
                    {def.fields?.some((f) => f.edit !== false) && !locked ? (
                      <button className="btn sm" disabled={!can(def.resource, "edit")} onClick={() => setForm({ row: r })}>
                        Edit
                      </button>
                    ) : null}{" "}
                    {(def.actions ?? [])
                      .filter((a) => a.when(r))
                      .map((a) => (
                        <button
                          key={a.path}
                          className={`btn sm${a.pri ? " pri" : ""}${a.bad ? " bad" : ""}`}
                          disabled={!can(def.resource, a.perm)}
                          onClick={() => setForm({ row: r, a })}
                        >
                          {a.label}
                        </button>
                      ))}
                  </td>
                </tr>
              ))
            ) : (
              <tr>
                <td colSpan={def.cols.length + 2} className="muted">
                  {rows ? "No records yet." : "Loading…"}
                </td>
              </tr>
            )}
          </tbody>
        </table>
      </div>
      {form ? (
        <ChildForm
          url={url}
          def={def}
          parent={parent}
          row={form.row}
          a={form.a}
          fields={fields.filter((f) => !f.viewOnly && (form.row || form.a ? true : f.create !== false))}
          onClose={() => setForm(null)}
          onSaved={() => {
            setForm(null);
            load();
          }}
        />
      ) : null}
    </div>
  );
}

function ChildForm({
  url,
  def,
  parent,
  row,
  a,
  fields,
  onClose,
  onSaved,
}: {
  url: string;
  def: ChildDef;
  parent: string;
  row: Row | null;
  a?: ActionDef;
  fields: FieldDef[];
  onClose: () => void;
  onSaved: () => void;
}) {
  const start = Object.fromEntries(fields.map((f) => [f.k, a ? "" : toText(f, row?.[f.k])]));
  const [vals, setVals] = useState<Record<string, string>>(start);
  const [labels, setLabels] = useState<Record<string, string>>({});
  const [errs, setErrs] = useState<Record<string, string>>({});
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);

  async function save() {
    const missing: Record<string, string> = {};
    for (const f of fields) if (f.req && !(vals[f.k] ?? "").trim() && !(row && !a && f.edit === false)) missing[f.k] = "Required.";
    if (Object.keys(missing).length) {
      setErrs(missing);
      setMsg("Please fill the required fields.");
      return;
    }
    setSaving(true);
    try {
      if (a && row) {
        const body: Record<string, unknown> = { version: row.version };
        for (const f of fields) {
          const v = toValue(f, vals[f.k] ?? "");
          if (v !== null) body[f.k] = v;
        }
        await api(`${url}/${String(row.id)}/${a.path}`, { method: "POST", body });
      } else if (row) {
        const body: Record<string, unknown> = { version: row.version };
        for (const f of fields) if (f.edit !== false && vals[f.k] !== start[f.k]) body[f.k] = toValue(f, vals[f.k] ?? "");
        await api(def.patchUrl ? def.patchUrl(String(row.id)) : `${url}/${String(row.id)}`, { method: "PATCH", body });
      } else {
        const body: Record<string, unknown> = def.parentField ? { [def.parentField]: parent } : {};
        for (const f of fields) {
          const v = toValue(f, vals[f.k] ?? "");
          if (v !== null) body[f.k] = v;
        }
        await api(def.createUrl ?? url, { method: "POST", body });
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
    <div className="card" style={{ marginTop: 10, borderStyle: "dashed" }}>
      <h4 style={{ margin: "0 0 8px" }}>{a ? a.label : row ? "Edit" : "Add"}</h4>
      <FieldForm
        fields={fields}
        vals={vals}
        labels={labels}
        errs={errs}
        ro={(f) => !!row && !a && f.edit === false}
        set={(k, v, l) => {
          setVals((s) => ({ ...s, [k]: v }));
          if (l !== undefined) setLabels((s) => ({ ...s, [k]: l }));
        }}
      />
      {msg ? <p className="er" style={{ color: "var(--bad)" }}>{msg}</p> : null}
      <div className="acts" style={{ justifyContent: "flex-end", marginTop: 8 }}>
        <button className="btn" type="button" onClick={onClose}>
          Cancel
        </button>
        <button className="btn pri" type="button" disabled={saving} onClick={save}>
          {saving ? "Saving…" : a ? a.label : "Save"}
        </button>
      </div>
    </div>
  );
}
