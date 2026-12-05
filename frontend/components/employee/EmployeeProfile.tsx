"use client";

// Employee profile in the side drawer: profile() of the design with its six tabs.
// Training, Nominees and Leave read their own modules' APIs once those are connected.

import { useEffect, useState, type ReactNode } from "react";
import { api } from "@/lib/api";
import { readError } from "@/lib/errors";
import { fmtD, moneyPoisha, todayIso } from "@/lib/format";
import { Drawer, Grid, Show } from "../Form";
import { GENDERS, MARITAL, label, type EmpRecord } from "./types";
import { BackgroundLists, familyDefs, pdsFamilyDefs, qualificationDefs } from "./Background";

const TABS = ["Personal", "Service", "Posting history", "Qualifications", "Experience & family", "Training", "Nominees", "Leave"] as const;
type Tab = (typeof TABS)[number];

interface Posting {
  id: string;
  office_name_en: string;
  designation_short_name: string;
  post_name_en: string;
  source: string;
  order_no: string | null;
  effective_from: string;
  effective_to: string | null;
}

const age = (dob: string | null) => {
  if (!dob) return "";
  const [y, m, d] = dob.split("-").map(Number);
  const [ty, tm, td] = todayIso().split("-").map(Number);
  let a = (ty ?? 0) - (y ?? 0);
  if ((tm ?? 0) < (m ?? 0) || ((tm ?? 0) === (m ?? 0) && (td ?? 0) < (d ?? 0))) a -= 1;
  return ` (age ${a})`;
};

function List({ items, empty = "No records for this employee." }: { items: ReactNode[]; empty?: string }) {
  return items.length ? (
    <ul>
      {items.map((x, i) => (
        <li key={i}>{x}</li>
      ))}
    </ul>
  ) : (
    <p className="muted">{empty}</p>
  );
}

/** A tab reading a list endpoint; shows a plain note when that module is not connected. */
function Related({ url, render, what }: { url: string; render: (r: Record<string, unknown>) => ReactNode; what: string }) {
  const [rows, setRows] = useState<Record<string, unknown>[] | null>(null);
  const [note, setNote] = useState("");
  useEffect(() => {
    let alive = true;
    api<{ items: Record<string, unknown>[] } | Record<string, unknown>[]>(url)
      .then((p) => alive && setRows(Array.isArray(p) ? p : p.items))
      .catch((e: unknown) => {
        if (!alive) return;
        const r = readError(e);
        setNote(r.msg === "The requested resource was not found." ? `${what} records are shown here once the ${what} module is connected.` : r.msg);
      });
    return () => {
      alive = false;
    };
  }, [url, what]);
  if (note) return <p className="muted">{note}</p>;
  if (!rows) return <p className="muted">Loading…</p>;
  return <List items={rows.map(render)} />;
}

export function EmployeeProfile({ id, onClose, onEdit }: { id: string; onClose: () => void; onEdit?: () => void }) {
  const [rec, setRec] = useState<EmpRecord | null>(null);
  const [tab, setTab] = useState<Tab>("Personal");
  const [postings, setPostings] = useState<Posting[] | null>(null);
  const [basic, setBasic] = useState<number | null | undefined>(undefined);
  const [err, setErr] = useState("");

  useEffect(() => {
    api<EmpRecord>(`/api/v1/employees/${id}`)
      .then(setRec)
      .catch((e: unknown) => setErr(readError(e).msg));
    api<{ basic_poisha: number }[]>(`/api/v1/employees/${id}/pay-history`)
      .then((r) => setBasic(r.length ? (r[r.length - 1]?.basic_poisha ?? null) : null))
      .catch(() => setBasic(undefined));
  }, [id]);

  useEffect(() => {
    if (tab === "Posting history" && postings === null) {
      api<Posting[]>(`/api/v1/employees/${id}/postings`)
        .then((r) => setPostings([...r].reverse()))
        .catch((e: unknown) => setErr(readError(e).msg));
    }
  }, [tab, id, postings]);

  const title = rec?.name ? `${rec.name.name_en} (${rec.employee_no})` : "Employee profile";
  let body: ReactNode = <p className="muted">Loading…</p>;
  if (rec) {
    const perm = rec.addresses?.permanent;
    if (tab === "Personal")
      body = (
        <Grid>
          <Show label="Name (Bengali)" v={rec.name?.name_bn} />
          <Show label="Father" v={rec.name?.father_name_en} />
          <Show label="Mother" v={rec.name?.mother_name_en} />
          <Show label="Spouse" v={rec.name?.spouse_name_en} />
          <Show label="Date of birth" v={rec.date_of_birth ? fmtD(rec.date_of_birth) + age(rec.date_of_birth) : ""} />
          <Show label="Gender" v={label(GENDERS, rec.gender)} />
          <Show label="Religion" v={rec.religion_name_en} />
          <Show label="Blood group" v={rec.blood_group} />
          <Show label="Marital status" v={label(MARITAL, rec.marital_status)} />
          <Show label="NID" v={rec.nid_last4 ? "•••• " + rec.nid_last4 : ""} />
          <Show label="E-TIN" v={rec.etin_last4 ? "•••• " + rec.etin_last4 : ""} />
          <Show label="Mobile" v={rec.mobile} />
          <Show label="Emergency contact" v={rec.emergency_mobile} />
          <Show label="Email" v={rec.email} />
          <Show label="Home district" v={rec.home_district_name_en} />
          <Show label="Languages" v={(rec.languages ?? []).join(", ")} />
          <Show label="Address" v={perm ? [perm.line_en, perm.thana_name_en, perm.district_name_en].filter(Boolean).join(", ") : ""} wide />
        </Grid>
      );
    if (tab === "Service")
      body = (
        <Grid>
          <Show label="Employee ID" v={rec.employee_no} />
          <Show label="Personal file no." v={rec.personal_file_no} />
          <Show label="Class" v={rec.class?.name_en} />
          <Show label="Designation" v={rec.posting?.designation_name_en} />
          <Show label="Post" v={rec.posting?.post_name_en} />
          <Show label="Grade" v={rec.posting?.grade_no ?? ""} />
          <Show label="Basic pay" v={basic === undefined ? "Restricted for your role" : basic === null ? "Not fixed yet" : moneyPoisha(basic)} />
          <Show label="Place of posting" v={rec.posting?.office_name_en} />
          <Show label="Posted since" v={fmtD(rec.posting?.effective_from)} />
          <Show label="Joined" v={fmtD(rec.joining_date)} />
          <Show label="PRL" v={fmtD(rec.prl_start_date)} />
          <Show label="Retirement" v={fmtD(rec.retirement_date)} />
          <Show label="Status" v={rec.status?.name_en} />
          <Show label="Quota" v={rec.quotas.map((q) => q.name_en).join(", ")} />
        </Grid>
      );
    if (tab === "Posting history")
      body =
        postings === null ? (
          <p className="muted">Loading…</p>
        ) : (
          <List
            items={postings.map(
              (p) =>
                `${fmtD(p.effective_from)} – ${p.effective_to ? fmtD(p.effective_to) : "now"} · ${p.office_name_en} · ${p.designation_short_name} · ${p.post_name_en}${p.order_no ? " · Order " + p.order_no : ""}`,
            )}
          />
        );
    if (tab === "Training")
      body = (
        <Related
          what="Training"
          url={`/api/v1/registers/train.hist?f.employee.eq=${id}&page_size=100`}
          render={(r) => [r.course_title, r.institute, [r.duration_value, r.duration_unit].filter(Boolean).join(" ")].filter(Boolean).join(" · ")}
        />
      );
    if (tab === "Nominees")
      body = (
        <Related
          what="Nominee"
          url={`/api/v1/registers/nom.nom.nominees?f.employee.eq=${id}&page_size=100`}
          render={(r) => `${String(r.name_en ?? "")} (${String(r.relation ?? "")}) ${String(r.share_bps ? Number(r.share_bps) / 100 : "")}% for ${String(r.scheme_name_en ?? "")}`}
        />
      );
    if (tab === "Qualifications") body = <BackgroundLists defs={qualificationDefs(id)} />;
    if (tab === "Experience & family") body = <BackgroundLists defs={[...pdsFamilyDefs(id), ...familyDefs(id)]} />;
    if (tab === "Leave")
      body = (
        <Related
          what="Leave"
          url={`/api/v1/employees/${id}/leave-account`}
          render={(r) => `${String(r.leave_type_name_en ?? "")}: ${String(r.balance_days ?? "")} days balance`}
        />
      );
  }

  return (
    <Drawer title={title} onClose={onClose} err={err}>
      {rec?.photo_document_id ? (
        // eslint-disable-next-line @next/next/no-img-element
        <img src={`/api/v1/documents/${rec.photo_document_id}/content`} alt="" style={{ maxHeight: 90, borderRadius: 10, marginBottom: 8 }} />
      ) : null}
      <div className="tabs">
        {TABS.map((t) => (
          <button key={t} type="button" className={`tab ${t === tab ? "on" : ""}`} onClick={() => setTab(t)}>
            {t}
          </button>
        ))}
      </div>
      {body}
      {onEdit ? (
        <div className="acts" style={{ marginTop: 12 }}>
          <button type="button" className="btn" onClick={onEdit}>
            Edit
          </button>
        </div>
      ) : null}
    </Drawer>
  );
}
