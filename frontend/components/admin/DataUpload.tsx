"use client";

// Data Upload (Settings): load existing records from a CSV or Excel (.xlsx) file - the staff
// already serving, offices, thanas. "Check file" tries every row and saves nothing; "Import"
// saves all rows or none (or sends the upload for approval when a rule asks for one).

import { useState } from "react";
import { upload } from "@/lib/api";
import { readError } from "@/lib/errors";
import { useSession } from "@/lib/session";
import { Head, Pill } from "../Screen";
import { LegacyUpload } from "./LegacyUpload";

const LEGACY = "legacy";

interface Kind {
  id: string;
  t: string;
  url: string;
  label: string;
  perm: [string, string];
  cols: string[];
  example: string[];
  notes: string[];
}

const KINDS: Kind[] = [
  {
    id: "employees",
    t: "Employees (staff already serving)",
    url: "/api/v1/admin/employees/import",
    label: "name_en",
    perm: ["employee_records", "create"],
    cols: ["employee_no", "name_en", "name_bn", "father_name_en", "mother_name_en", "spouse_name_en", "date_of_birth", "gender", "religion_code", "blood_group", "marital_status", "mobile", "email", "home_district_code", "joining_date", "permanent_address", "mailing_address", "office_code", "designation_code", "post_code", "class_code", "status_code", "posted_since"],
    example: ["10245", "Md. Rahim Uddin", "মোঃ রহিম উদ্দিন", "Abdul Karim", "Rahima Begum", "", "04/03/1985", "male", "islam", "B+", "married", "01712345678", "", "DS-81", "01/07/2010", "Village X, PO Y, PS Z", "", "HO-0001", "officer", "second_officer", "permanent", "employed", "01/01/2022"],
    notes: [
      "Required: name_en, father_name_en, mother_name_en, date_of_birth, gender, home_district_code, joining_date, permanent_address, office_code, designation_code, post_code.",
      "Dates as DD/MM/YYYY or YYYY-MM-DD. gender: male, female or third_gender. Empty employee_no takes the next number.",
      "Codes are the codes in Parameters › Setup lists (offices, designations, posts, other lists) and the district codes.",
      "Empty mailing_address = the permanent address; empty class_code = permanent; empty status_code = employed; empty posted_since = joining date.",
      "NID, E-TIN, photo, pay fixation, PF and leave balances are entered afterwards on their own screens.",
    ],
  },
  {
    id: "offices",
    t: "Offices",
    url: "/api/v1/admin/offices/import",
    label: "office_code",
    perm: ["organisation", "create"],
    cols: ["office_code", "name_en", "name_bn", "office_level", "parent_code", "district_code", "address_line", "phone", "email", "opened_on"],
    example: ["BR-0101", "Natore Branch", "নাটোর শাখা", "branch", "ZN-01", "DS-69", "Station Road, Natore", "", "", "1990-01-01"],
    notes: ["office_level: head_office, division, zone or branch. parent_code may be an office earlier or later in the same file."],
  },
  {
    id: "thanas",
    t: "Thanas / Upazilas",
    url: "/api/v1/admin/geo/thanas/import",
    label: "name_en",
    perm: ["masters", "edit"],
    cols: ["district_code", "name_en", "name_bn", "code"],
    example: ["DS-81", "Paba", "পবা", ""],
    notes: ["district_code is the code of an existing district."],
  },
];

interface Report {
  committed: boolean;
  rows: number;
  failed: number;
  results: Record<string, unknown>[];
}

const csvCell = (v: string) => (/[",\n]/.test(v) ? `"${v.replace(/"/g, '""')}"` : v);

function template(k: Kind) {
  const text = [k.cols, k.example].map((r) => r.map(csvCell).join(",")).join("\r\n") + "\r\n";
  // UTF-8 with a byte-order mark so that Excel shows Bengali correctly.
  const url = URL.createObjectURL(new Blob(["﻿" + text], { type: "text/csv;charset=utf-8" }));
  const a = document.createElement("a");
  a.href = url;
  a.download = `${k.id}_template.csv`;
  a.click();
  URL.revokeObjectURL(url);
}

export function DataUploadPage() {
  const { can } = useSession();
  const [kind, setKind] = useState<Kind>(KINDS[0]!);
  const [legacy, setLegacy] = useState(false);
  const [file, setFile] = useState<File | null>(null);
  const [report, setReport] = useState<Report | null>(null);
  const [msg, setMsg] = useState("");
  const [busy, setBusy] = useState(false);
  const allowed = can(kind.perm[0], kind.perm[1]);

  async function send(commit: boolean) {
    if (!file) return;
    setBusy(true);
    setMsg("");
    const form = new FormData();
    form.append("file", file);
    try {
      const r = await upload<Report | { approval_request_id: string }>(`${kind.url}${commit ? "?commit=true" : ""}`, form);
      if ("approval_request_id" in r) {
        setReport(null);
        setMsg("The upload was sent for approval. It is imported when a checker approves it.");
      } else {
        setReport(r);
        setMsg(r.committed ? `${r.rows} row(s) imported.` : r.failed ? `${r.failed} of ${r.rows} row(s) have errors. Correct them and check again.` : `All ${r.rows} row(s) are correct. Nothing is saved yet: press Import.`);
      }
    } catch (e) {
      const detail = e && typeof e === "object" && "detail" in e ? (e as { detail: unknown }).detail : null;
      if (detail && typeof detail === "object" && "results" in detail) setReport(detail as Report);
      else setReport(null);
      const err = readError(e).msg;
      const d = detail as { missing?: string[]; extra?: string[] } | null;
      setMsg(d && (d.missing?.length || d.extra?.length) ? `${err} Missing: ${(d.missing ?? []).join(", ") || "none"}. Not expected: ${(d.extra ?? []).join(", ") || "none"}.` : err);
    } finally {
      setBusy(false);
    }
  }

  const checkedOk = report !== null && !report.committed && report.failed === 0;
  const picker = (
    <div className="fld">
      <label htmlFor="du_kind">What to upload</label>
      <select
        id="du_kind"
        value={legacy ? LEGACY : kind.id}
        onChange={(e) => {
          setLegacy(e.target.value === LEGACY);
          setKind(KINDS.find((k) => k.id === e.target.value) ?? KINDS[0]!);
          setReport(null);
          setMsg("");
        }}
      >
        {KINDS.map((k) => (
          <option key={k.id} value={k.id}>
            {k.t}
          </option>
        ))}
        <option value={LEGACY}>Old HR system database (.sql dump)</option>
      </select>
    </div>
  );
  const head = <Head t="Data Upload" sub="Load existing records from a CSV or Excel file, or the old HR system's database. Every record is checked first." />;
  if (legacy)
    return (
      <>
        {head}
        <LegacyUpload picker={picker} initialFile={file && /\.sql$/i.test(file.name) ? file : null} />
      </>
    );
  return (
    <>
      {head}
      <div className="grid two" style={{ marginTop: 12 }}>
        <div className="card">
          <h3>Upload</h3>
          <div className="fg">
            {picker}
            <div className="fld">
              <label htmlFor="du_file">File (.csv or .xlsx)</label>
              <input
                id="du_file"
                type="file"
                accept=".csv,.xlsx,text/csv,application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                onChange={(e) => {
                  const f = e.target.files?.[0] ?? null;
                  setFile(f);
                  setReport(null);
                  setMsg("");
                  // A .sql file is the old HR system's database: switch to that upload.
                  if (f && /\.sql$/i.test(f.name)) setLegacy(true);
                }}
              />
              <small>The first row must hold the column names of the template. At most 5,000 rows and 10 MB.</small>
            </div>
          </div>
          <div className="acts" style={{ marginTop: 8 }}>
            <button className="btn" onClick={() => template(kind)}>
              Download template
            </button>
            <button className="btn" disabled={!file || busy || !allowed} onClick={() => void send(false)}>
              {busy ? "Working..." : "Check file"}
            </button>
            <button className="btn pri" disabled={!file || busy || !allowed || !checkedOk} onClick={() => void send(true)}>
              Import
            </button>
          </div>
          {!allowed ? <p className="muted">You do not have permission to upload {kind.t.toLowerCase()}.</p> : null}
          {msg ? <p style={{ marginTop: 8 }}>{msg}</p> : null}
        </div>
        <div className="card">
          <h3>Columns</h3>
          <p className="muted" style={{ wordBreak: "break-word" }}>
            {kind.cols.join(", ")}
          </p>
          <ul>
            {kind.notes.map((n) => (
              <li key={n} className="muted">
                {n}
              </li>
            ))}
          </ul>
        </div>
      </div>
      {report ? (
        <div className="card" style={{ marginTop: 12 }}>
          <h3>Result of each row</h3>
          <div className="tw">
            <table>
              <thead>
                <tr>
                  <th>Row</th>
                  <th>{kind.label}</th>
                  <th>Result</th>
                </tr>
              </thead>
              <tbody>
                {report.results.map((r) => (
                  <tr key={String(r.row)}>
                    <td>{String(r.row)}</td>
                    <td>{String(r[kind.label] ?? "")}</td>
                    <td>{r.result === "ok" ? <Pill v={report.committed ? "Imported" : "Correct"} /> : <span style={{ color: "var(--bad)" }}>{String(r.result)}</span>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      ) : null}
    </>
  );
}
