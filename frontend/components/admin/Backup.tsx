"use client";

// Backup and Recovery (backup() in the design): site status, integrity check, backup
// history, and the scheduled jobs of spec 42 (/api/v1/ops). Backups themselves run on
// the server (scheduled task or backend\tools\backup_now.ps1) as rakub_owner, so this
// screen shows them but cannot start one.

import { useCallback, useEffect, useState } from "react";
import { api, type Page } from "@/lib/api";
import { readError } from "@/lib/errors";
import { fmtTs } from "@/lib/format";
import { useSession } from "@/lib/session";
import { Head, Pill } from "../Screen";

type R = Record<string, unknown>;

interface JobItem {
  job_code: string;
  title: string;
  schedule: string;
  enabled: boolean;
  next_run_at: string;
  last_run: R | null;
}

interface JobList {
  items: JobItem[];
  backup: { run: { schedule: string; next_run_at: string }; verify: { schedule: string; next_run_at: string } };
}

const STATUS: Record<string, string> = { ok: "Success", failed: "Failed", running: "Running", skipped: "Skipped" };
const status = (v: unknown) => STATUS[String(v)] ?? String(v ?? "");
const cap = (v: unknown) => String(v ?? "").replace(/^./, (c) => c.toUpperCase());

function HealthResult({ run }: { run: R }) {
  const result = (run.result ?? {}) as { checks?: number; failed?: { check: string; detail: string }[] };
  if (run.status === "running") return <p className="muted">Checking...</p>;
  if (run.status === "skipped") return <p className="muted">The check is switched off (parameter job_enabled_health) or already running.</p>;
  const failed = result.failed ?? [];
  return (
    <>
      <ul>
        <li>
          Checks run: <b>{result.checks ?? 0}</b>
        </li>
        {failed.length ? (
          failed.map((f) => (
            <li key={f.check}>
              {f.check}: <b>failed</b> {f.detail ? <span className="muted">({f.detail})</span> : null}
            </li>
          ))
        ) : run.status === "ok" ? (
          <li>
            All checks: <b>passed</b>
          </li>
        ) : null}
      </ul>
      {run.error_text ? <p style={{ color: "var(--bad)" }}>{String(run.error_text)}</p> : null}
      <p className="muted">{fmtTs(String(run.finished_at ?? run.started_at))}</p>
    </>
  );
}

export function BackupPage() {
  const { can } = useSession();
  const canRun = can("audit_trail", "edit");
  const [ready, setReady] = useState<boolean | null>(null);
  const [backups, setBackups] = useState<R[]>([]);
  const [jobs, setJobs] = useState<JobList | null>(null);
  const [health, setHealth] = useState<R | null>(null);
  const [note, setNote] = useState("");
  const [err, setErr] = useState("");
  const [busy, setBusy] = useState("");

  const load = useCallback(async () => {
    try {
      const [b, j] = await Promise.all([
        api<Page<R>>("/api/v1/ops/backups", { query: { sort: "-started", page_size: 30 } }),
        api<JobList>("/api/v1/ops/jobs"),
      ]);
      setBackups(b.items);
      setJobs(j);
      setErr("");
    } catch (e) {
      setErr(readError(e).msg);
    }
    fetch("/api/v1/health/ready", { cache: "no-store" })
      .then((r) => setReady(r.ok))
      .catch(() => setReady(false));
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const latestRun = async (code: string): Promise<R | null> => {
    const p = await api<Page<R>>("/api/v1/ops/job-runs", { query: { [`f.job.eq`]: code, sort: "-started", page_size: 1 } });
    return p.items[0] ?? null;
  };

  const runJob = async (code: string) => {
    setBusy(code);
    setErr("");
    try {
      const before = (await latestRun(code))?.id ?? null;
      await api(`/api/v1/ops/jobs/${code}/run`, { method: "POST", body: {} });
      // The job runs after the answer: wait for its new run row to finish (up to 2 minutes).
      for (let i = 0; i < 120; i++) {
        await new Promise((r) => window.setTimeout(r, 1000));
        const run = await latestRun(code);
        if (run && run.id !== before) {
          if (code === "health") setHealth(run);
          if (run.status !== "running") break;
        }
      }
      await load();
    } catch (e) {
      setErr(readError(e).msg);
    } finally {
      setBusy("");
    }
  };

  return (
    <>
      <Head t="Backup and Recovery" sub="Backups run on the server every night; integrity checks and scheduled jobs are shown below." />
      {err ? <p style={{ color: "var(--bad)", marginTop: 12 }}>{err}</p> : null}
      <div className="grid two" style={{ marginTop: 12 }}>
        <div className="card">
          <h3>Primary and DR sites</h3>
          <p>
            Data Centre (DC){" "}
            <span className={`pill ${ready === null ? "" : ready ? "o" : "b"}`}>{ready === null ? "Checking" : ready ? "Online" : "Not ready"}</span>
            <br />
            Disaster Recovery (DR) <span className="pill">Monitored by the DBA</span>
          </p>
          <p className="muted">
            The DR server is a streaming replica of the database (docs\DR_REPLICATION.md). Automatic archiving period is set in parameters
            (archive_after_years).
            {jobs ? ` Next backup: ${fmtTs(jobs.backup.run.next_run_at)}; next verification: ${fmtTs(jobs.backup.verify.next_run_at)}.` : ""}
          </p>
          <div className="acts">
            <button className="btn pri" onClick={() => setNote("A full backup runs on the server as the database owner. For one now, an administrator runs backend\\tools\\backup_now.ps1 on the server; it appears in the history below.")}>
              Run full backup now
            </button>
            <button className="btn" disabled={!canRun || busy !== ""} onClick={() => void runJob("health")}>
              {busy === "health" ? "Checking..." : "Check database integrity"}
            </button>
          </div>
          {note ? <p className="muted">{note}</p> : null}
          <div id="integ">{health ? <HealthResult run={health} /> : null}</div>
        </div>
        <div className="card">
          <h3>Backup history</h3>
          <div className="tw">
            <table>
              <thead>
                <tr>
                  <th>When</th>
                  <th>Mode</th>
                  <th>Scope</th>
                  <th>Site</th>
                  <th>Result</th>
                  <th>Verified</th>
                </tr>
              </thead>
              <tbody>
                {backups.length ? (
                  backups.map((b) => (
                    <tr key={String(b.id)} title={b.error_text ? String(b.error_text) : undefined}>
                      <td>{fmtTs(String(b.started_at))}</td>
                      <td>{cap(b.kind)}</td>
                      <td>{b.files_copied == null ? "Database + files" : `Database + ${String(b.files_copied)} new files`}</td>
                      <td>DC</td>
                      <td>
                        <Pill v={status(b.status)} />
                      </td>
                      <td>{b.verify_status ? <Pill v={b.verify_status === "ok" ? "Passed" : "Failed"} /> : <span className="muted">Not yet</span>}</td>
                    </tr>
                  ))
                ) : (
                  <tr>
                    <td colSpan={6} className="muted">
                      No backup has been recorded yet.
                    </td>
                  </tr>
                )}
              </tbody>
            </table>
          </div>
        </div>
      </div>
      <div className="card" style={{ marginTop: 12 }}>
        <h3>Scheduled jobs</h3>
        <div className="tw">
          <table>
            <thead>
              <tr>
                <th>Job</th>
                <th>Schedule</th>
                <th>Next run</th>
                <th>Last run</th>
                <th>Result</th>
                <th></th>
              </tr>
            </thead>
            <tbody>
              {(jobs?.items ?? []).map((j) => (
                <tr key={j.job_code} title={j.last_run?.error_text ? String(j.last_run.error_text) : undefined}>
                  <td>
                    {j.title} <span className="muted">({j.job_code})</span>
                  </td>
                  <td>{j.schedule}</td>
                  <td>{j.enabled ? fmtTs(j.next_run_at) : <span className="pill">Switched off</span>}</td>
                  <td>{j.last_run ? `${fmtTs(String(j.last_run.started_at))} (${cap(j.last_run.triggered_by)})` : <span className="muted">Never</span>}</td>
                  <td>{j.last_run ? <Pill v={status(j.last_run.status)} /> : null}</td>
                  <td>
                    {canRun ? (
                      <button className="btn" disabled={busy !== ""} onClick={() => void runJob(j.job_code)}>
                        {busy === j.job_code ? "Running..." : "Run now"}
                      </button>
                    ) : null}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </>
  );
}
