"use client";

// Data Upload > Old HR system database (spec 45): the old system's MariaDB dump (.sql) is
// uploaded once. "Check file" runs the whole load and saves nothing; "Import" loads the same
// file for real (offices, designations, employees with history, education, training, PF).
// Both run on the server for a few minutes; this card asks for the state every 3 seconds.

import { useEffect, useState, type ReactNode } from "react";
import { api, upload } from "@/lib/api";
import { readError } from "@/lib/errors";
import { useSession } from "@/lib/session";
import { Pill } from "../Screen";

const LEGACY_URL = "/api/v1/admin/legacy-import";

interface Job {
  job_id: string;
  file_name: string;
  size: number;
  state:
    "checking" | "checked" | "importing" | "imported" | "failed" | "waiting";
  error: string | null;
  committed: boolean;
  loaded: Record<string, number>;
  problems: number;
  summary: { table: string; field: string; count: number }[];
  reports: string[];
}

const LABELS: Record<string, string> = {
  employees: "Employees",
  "employees.already_present": "Employees already in the system (missing parts added)",
  "personal.pds_details": "Personal Data Sheet details",
  spouse: "Spouses",
  "personal.spouse": "Spouses (from the personal row)",
  child: "Children",
  "transfer.as_recorded": "Transfers (PDS history)",
  "promotion_history.as_recorded": "Promotions (PDS history)",
  "reward.as_recorded": "Rewards (PDS history)",
  "punishment.as_recorded": "Punishments (PDS history)",
  "lien.as_recorded": "Liens (PDS history)",
  "personal.permanent_address_parts": "Permanent address parts",
  "personal.mailing_address_parts": "Present address parts",
  "education.session_roll": "Education session / roll",
  "training.title_evaluation": "Training title / evaluation",
  "personal.nid": "NIDs",
  "personal.etin": "E-TINs",
  "personal.account_salary": "Salary accounts",
  offices: "Offices",
  departments: "Head office departments",
  designations: "Designations",
  education: "Education rows",
  training: "Trainings",
  transfer: "Transfers (service book)",
  promotion_history: "Promotions (service book)",
  reward: "Rewards (service book)",
  lien: "Liens (service book)",
  "personal.pfno": "PF accounts",
  "personal.jaibb": "JAIBB results",
  "personal.daibb": "DAIBB results",
  "personal.quota": "Quotas",
};

const n = (v: number) => v.toLocaleString("en-IN");
const running = (j: Job | null) =>
  j !== null && (j.state === "checking" || j.state === "importing");

export function LegacyUpload({ picker, initialFile = null }: { picker: ReactNode; initialFile?: File | null }) {
  const { can } = useSession();
  const allowed =
    can("employee_records", "create") && can("organisation", "create");
  const [file, setFile] = useState<File | null>(initialFile);
  const [job, setJob] = useState<Job | null>(null);
  const [msg, setMsg] = useState("");
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (!running(job)) return;
    const id = job!.job_id;
    const t = setInterval(() => {
      api<Job>(`${LEGACY_URL}/${id}`)
        .then(setJob)
        .catch((e) => setMsg(readError(e).msg));
    }, 3000);
    return () => clearInterval(t);
  }, [job]);

  async function check() {
    if (!file) return;
    setBusy(true);
    setMsg("");
    setJob(null);
    const form = new FormData();
    form.append("file", file);
    try {
      setJob(await upload<Job>(LEGACY_URL, form));
    } catch (e) {
      setMsg(readError(e).msg);
    } finally {
      setBusy(false);
    }
  }

  async function commit() {
    if (!job) return;
    if (
      !confirm(
        `Import ${n(job.loaded.employees ?? 0)} employee(s) and their records from ${job.file_name}? This saves the data.`,
      )
    )
      return;
    setMsg("");
    try {
      setJob(await api<Job>(`${LEGACY_URL}/${job.job_id}/commit`, { method: "POST" }));
    } catch (e) {
      setMsg(readError(e).msg);
    }
  }

  const status =
    job === null
      ? ""
      : job.state === "checking"
        ? "Checking the file. Nothing is saved. This takes a few minutes for the full database..."
        : job.state === "importing"
          ? "Importing. This takes a few minutes; do not close the server..."
          : job.state === "checked"
            ? `Check finished. Nothing is saved yet: ${n(job.loaded.employees ?? 0)} employee(s) can be loaded, ${n(job.problems)} problem(s) reported. Read the problem report, then press Import.`
            : job.state === "imported"
              ? `Imported: ${n(job.loaded.employees ?? 0)} employee(s) and their records. ${n(job.problems)} problem(s) were not loaded (see the report).`
              : job.state === "failed"
                ? (job.error ?? "The run failed.")
                : "";

  return (
    <>
      <div className="grid two" style={{ marginTop: 12 }}>
        <div className="card">
          <h3>Upload</h3>
          <div className="fg">
            {picker}
            <div className="fld">
              <label htmlFor="du_legacy">File (.sql)</label>
              <input
                id="du_legacy"
                type="file"
                accept=".sql,application/sql,text/plain"
                disabled={running(job)}
                onChange={(e) => {
                  setFile(e.target.files?.[0] ?? null);
                  setJob(null);
                  setMsg("");
                }}
              />
              <small>
                The old system's full database dump (MariaDB / MySQL .sql file).
                At most 512 MB.
              </small>
              {file ? <small>Selected: {file.name}</small> : null}
            </div>
          </div>
          <div className="acts" style={{ marginTop: 8 }}>
            <button
              className="btn"
              disabled={!file || busy || !allowed || running(job)}
              onClick={() => void check()}
            >
              {busy
                ? "Uploading..."
                : job?.state === "checking"
                  ? "Checking..."
                  : "Check file"}
            </button>
            <button
              className="btn pri"
              disabled={!allowed || job?.state !== "checked"}
              onClick={() => void commit()}
            >
              {job?.state === "importing" ? "Importing..." : "Import"}
            </button>
          </div>
          {!allowed ? (
            <p className="muted">
              You need create permission on employee records and organisation.
            </p>
          ) : null}
          {status ? (
            <p
              style={{
                marginTop: 8,
                color: job?.state === "failed" ? "var(--bad)" : undefined,
              }}
            >
              {status}
            </p>
          ) : null}
          {msg ? (
            <p style={{ marginTop: 8, color: "var(--bad)" }}>{msg}</p>
          ) : null}
        </div>
        <div className="card">
          <h3>What is loaded</h3>
          <ul>
            <li className="muted">
              Offices (divisions, zones, audit offices, branches), head office
              departments and designations.
            </li>
            <li className="muted">
              Employees: names, parents, spouse, birth, addresses, present
              posting, class, status, quotas, PF account, JAIBB/DAIBB, NID,
              E-TIN and salary account.
            </li>
            <li className="muted">
              Education, trainings, and the service book: transfers, promotions,
              rewards and liens.
            </li>
            <li className="muted">
              Personal Data Sheet: all other PDS fields, spouses, children and the
              old transfer, promotion, reward, punishment and lien records.
            </li>
            <li className="muted">
              Values are loaded as they are. A row the system's rules refuse, or
              one missing a required value, is not loaded and is listed in the
              problem report.
            </li>
            <li className="muted">
              Employees whose number is already in the system are not loaded
              again: only what they still miss is added (PDS fields, and NID,
              E-TIN and accounts when the key is set). Values already stored are
              never changed, so the same file can be imported again.
            </li>
            <li className="muted">
              Login accounts and passwords in the old database are never read.
            </li>
          </ul>
        </div>
      </div>
      {job && (job.state === "checked" || job.state === "imported") ? (
        <div className="grid two" style={{ marginTop: 12 }}>
          <div className="card">
            <h3>{job.committed ? "Loaded" : "Can be loaded"}</h3>
            <div className="tw">
              <table>
                <thead>
                  <tr>
                    <th>Item</th>
                    <th style={{ textAlign: "right" }}>Count</th>
                  </tr>
                </thead>
                <tbody>
                  {Object.entries(job.loaded).map(([k, v]) => (
                    <tr key={k}>
                      <td>{LABELS[k] ?? k}</td>
                      <td style={{ textAlign: "right" }}>{n(v)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <div style={{ marginTop: 8 }}>
              <Pill v={job.committed ? "Imported" : "Checked"} />
            </div>
          </div>
          <div className="card">
            <h3>Not loaded ({n(job.problems)})</h3>
            <div className="acts" style={{ marginBottom: 8 }}>
              {job.reports.map((r) => (
                <a
                  key={r}
                  className="btn"
                  href={`${LEGACY_URL}/${job.job_id}/files/${r}`}
                  download={r}
                >
                  {r === "legacy_import_problems.csv"
                    ? "Problem report (CSV)"
                    : "Old fields not stored (CSV)"}
                </a>
              ))}
            </div>
            <div className="tw">
              <table>
                <thead>
                  <tr>
                    <th>Old table</th>
                    <th>Field</th>
                    <th style={{ textAlign: "right" }}>Rows</th>
                  </tr>
                </thead>
                <tbody>
                  {job.summary.map((s) => (
                    <tr key={`${s.table}.${s.field}`}>
                      <td>{s.table}</td>
                      <td>{s.field}</td>
                      <td style={{ textAlign: "right" }}>{n(s.count)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        </div>
      ) : null}
    </>
  );
}
