"use client";

// Form pieces copied from the design file: the side drawer (modal()), a field
// (fieldHtml()), a section heading (.sec) and the two pickers every register needs.

import { useEffect, useId, useState, type FormEvent, type ReactNode } from "react";
import { api, type Page } from "@/lib/api";
import { lookupLabel, useLookup, type LookupName } from "@/lib/lookups";

export function Drawer({
  title,
  onClose,
  onSubmit,
  saving,
  err,
  children,
  wide,
  submitLabel = "Save",
}: {
  title: string;
  onClose: () => void;
  onSubmit?: () => void;
  saving?: boolean;
  err?: string;
  children: ReactNode;
  wide?: boolean;
  submitLabel?: string;
}) {
  useEffect(() => {
    const k = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    window.addEventListener("keydown", k);
    return () => window.removeEventListener("keydown", k);
  }, [onClose]);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (onSubmit && !saving) onSubmit();
  };
  return (
    <div className="ov drawer" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <form className={`modal${wide ? " wide" : ""}`} role="dialog" aria-modal="true" aria-label={title} onSubmit={submit}>
        <div className="head">
          <h2>{title}</h2>
          <button type="button" className="btn sm" onClick={onClose}>
            Close
          </button>
        </div>
        {children}
        {err ? (
          <p className="er" style={{ color: "var(--bad)", marginTop: 10 }} role="alert">
            {err}
          </p>
        ) : null}
        <div className="acts" style={{ marginTop: 14, justifyContent: "flex-end" }}>
          {onSubmit ? (
            <>
              <button type="button" className="btn" onClick={onClose}>
                Cancel
              </button>
              <button className="btn pri" type="submit" disabled={saving}>
                {saving ? "Saving…" : submitLabel}
              </button>
            </>
          ) : (
            <button type="button" className="btn" onClick={onClose}>
              Close
            </button>
          )}
        </div>
      </form>
    </div>
  );
}

/** Centered dialog (the design's plain .ov .modal), used for print previews. */
export function Dialog({
  title,
  onClose,
  acts,
  children,
  wide = true,
}: {
  title: string;
  onClose: () => void;
  acts?: ReactNode;
  children: ReactNode;
  wide?: boolean;
}) {
  useEffect(() => {
    const k = (e: KeyboardEvent) => e.key === "Escape" && onClose();
    window.addEventListener("keydown", k);
    return () => window.removeEventListener("keydown", k);
  }, [onClose]);
  return (
    <div className="ov" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <div className={`modal${wide ? " wide" : ""}`} role="dialog" aria-modal="true" aria-label={title}>
        <div className="head">
          <h2>{title}</h2>
          <div className="acts">
            {acts}
            <button className="btn sm" onClick={onClose}>
              Close
            </button>
          </div>
        </div>
        {children}
      </div>
    </div>
  );
}

export function Grid({ children }: { children: ReactNode }) {
  return <div className="fg">{children}</div>;
}

export function Sec({ t }: { t: string }) {
  return <div className="sec">{t}</div>;
}

export function Fld({
  label,
  req,
  help,
  err,
  wide,
  htmlFor,
  children,
}: {
  label: string;
  req?: boolean;
  help?: string;
  err?: string;
  wide?: boolean;
  htmlFor?: string;
  children: ReactNode;
}) {
  return (
    <div className={`fld${wide ? " wide" : ""}`}>
      <label htmlFor={htmlFor}>
        {label}
        {req ? (
          <>
            {" "}
            <i>*</i>
          </>
        ) : null}
      </label>
      {children}
      {help ? <small>{help}</small> : null}
      {err ? <span className="er">{err}</span> : null}
    </div>
  );
}

/** Read-only value in a view drawer (profile() in the design). */
export function Show({ label, v, wide }: { label: string; v: ReactNode; wide?: boolean }) {
  return (
    <div className={`fld${wide ? " wide" : ""}`}>
      <label>{label}</label>
      <div>{v === null || v === undefined || v === "" ? "-" : v}</div>
    </div>
  );
}

export function LookupSelect({
  name,
  value,
  onChange,
  id,
  disabled,
  bad,
  filter,
}: {
  name: LookupName;
  value: string;
  onChange: (v: string, label: string) => void;
  id?: string;
  disabled?: boolean;
  bad?: boolean;
  filter?: (r: { code: string; extra: Record<string, unknown> }) => boolean;
}) {
  const rows = useLookup(name).filter((r) => !filter || filter(r));
  return (
    <select
      id={id}
      value={value}
      disabled={disabled}
      className={bad ? "bad" : ""}
      onChange={(e) => onChange(e.target.value, e.target.selectedOptions[0]?.text ?? "")}
    >
      <option value="">Select…</option>
      {rows.map((r) => (
        <option key={r.id} value={r.id}>
          {lookupLabel(name, r)}
        </option>
      ))}
    </select>
  );
}

interface EmpRow {
  id: string;
  employee_no: string;
  name_en: string;
  designation_short_name: string | null;
  office_name_en: string | null;
}

/** Employee picker: type a name or ID, pick from the matches (the design's names list). */
export function EmployeePick({
  value,
  label,
  onChange,
  id,
  disabled,
  bad,
}: {
  value: string;
  label: string;
  onChange: (id: string, label: string, row?: EmpRow) => void;
  id?: string;
  disabled?: boolean;
  bad?: boolean;
}) {
  const listId = useId();
  const [text, setText] = useState(label);
  const [rows, setRows] = useState<EmpRow[]>([]);
  useEffect(() => setText(label), [label]);
  useEffect(() => {
    const q = text.trim();
    if (!q || rows.some((r) => show(r) === q)) return;
    let alive = true;
    const t = window.setTimeout(() => {
      api<Page<EmpRow>>("/api/v1/employees", { query: { q, page_size: 15, sort: "name" } })
        .then((p) => alive && setRows(p.items))
        .catch(() => alive && setRows([]));
    }, 250);
    return () => {
      alive = false;
      window.clearTimeout(t);
    };
  }, [text, rows]);
  return (
    <>
      <input
        id={id}
        list={listId}
        value={text}
        disabled={disabled}
        className={bad ? "bad" : ""}
        placeholder="Type name or employee ID"
        autoComplete="off"
        onChange={(e) => {
          const v = e.target.value;
          setText(v);
          const hit = rows.find((r) => show(r) === v);
          if (hit) onChange(hit.id, v, hit);
          else if (value) onChange("", v);
        }}
      />
      <datalist id={listId}>
        {rows.map((r) => (
          <option key={r.id} value={show(r)}>
            {[r.designation_short_name, r.office_name_en].filter(Boolean).join(" · ")}
          </option>
        ))}
      </datalist>
    </>
  );
}

export const show = (r: { name_en: string; employee_no: string }) => `${r.name_en} (${r.employee_no})`;
