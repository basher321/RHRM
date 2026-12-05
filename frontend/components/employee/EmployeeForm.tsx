"use client";

// New employee (joining an issued appointment) and Edit employee, with the sections and
// labels of the design's EMP form: Personal, Identity and contact, Service, Documents.
//
// New: POST /appointments/{id}/join creates the record and gives the first posting,
// class and 'employed' status; then NID / E-TIN, quota and documents are saved.
// Edit: changed core fields by PATCH; name and address changes as dated history rows;
// NID / E-TIN only when typed again. Personal Data Sheet fields (spec 47): PUT pds-details,
// salary account (bank-accounts) and cash security account, both stored encrypted. Posting, designation, class and status change only
// through Joining & Release orders; basic pay through Pay Fixation.

import { useEffect, useMemo, useState } from "react";
import { api, upload, type Page } from "@/lib/api";
import { readError } from "@/lib/errors";
import { fmtD, moneyPoisha, todayIso } from "@/lib/format";
import { Drawer, Fld, Grid, Sec, Show } from "../Form";
import { useFieldHelp } from "@/lib/fieldHelp";
import { FieldInput, type FieldDef } from "../Register";
import { BLOOD, DOB_SOURCES, GENDERS, MARITAL, type EmpRecord } from "./types";

type Vals = Record<string, string>;

const PERSONAL: FieldDef[] = [
  { k: "employee_no", t: "Employee ID", help: "Assigned on save." },
  { k: "name_en", t: "Name (English)", req: true },
  { k: "name_bn", t: "Name (Bengali)" },
  { k: "first_name_en", t: "First Name", help: "Optional parts of the English name." },
  { k: "middle_name_en", t: "Middle Name" },
  { k: "last_name_en", t: "Last Name" },
  { k: "father_name_en", t: "Father's Name", req: true },
  { k: "mother_name_en", t: "Mother's Name", req: true },
  { k: "spouse_name_en", t: "Spouse's Name" },
  { k: "date_of_birth", t: "Date of Birth", type: "date", req: true, help: "As per SSC / Class VIII certificate and NID." },
  { k: "gender", t: "Gender", type: "select", opts: GENDERS, req: true },
  { k: "religion_id", t: "Religion", type: "lookup", lookup: "religions" },
  { k: "blood_group", t: "Blood Group", type: "select", opts: BLOOD },
  { k: "marital_status", t: "Marital Status", type: "select", opts: MARITAL },
  { k: "languages", t: "Languages Known", help: "Separate with commas, e.g. Bangla, English." },
  { k: "birth_place", t: "Birth Place" },
  { k: "birth_certificate_no", t: "Birth Certificate No." },
  { k: "passport_no", t: "Passport No." },
  { k: "hobby", t: "Hobby" },
  { k: "extra_curricular", t: "Extra Curriculum", type: "area" },
];

const CONTACT: FieldDef[] = [
  { k: "nid", t: "NID", req: true },
  { k: "etin", t: "E-TIN", help: "12 digits. Stored encrypted." },
  { k: "mobile", t: "Mobile", req: true },
  { k: "emergency_mobile", t: "Emergency Contact Mobile", req: true },
  { k: "father_mobile", t: "Father's Contact No." },
  { k: "mother_mobile", t: "Mother's Contact No." },
  { k: "email", t: "Email" },
  { k: "nationality", t: "Nationality" },
  { k: "home_district_id", t: "Home District", type: "lookup", lookup: "geo_districts" },
  { k: "other_line", t: "Any Other Address", type: "area" },
];

// Address parts as on the Personal Data Sheet; the address line is built from them.
const ADDR_KEYS = ["village", "house_no", "road_block", "post_office", "union_ward", "thana_text", "geo_district_id"] as const;
const addrFields = (p: "perm" | "mail", editing: boolean): FieldDef[] => [
  { k: `${p}_village`, t: "Village / Area", req: p === "perm", help: p === "mail" && !editing ? "Leave the present address empty when it is the permanent address." : undefined },
  { k: `${p}_house_no`, t: "House No" },
  { k: `${p}_road_block`, t: "Road / Block / Sector" },
  { k: `${p}_post_office`, t: "Post Office" },
  { k: `${p}_union_ward`, t: "Union / Ward No." },
  { k: `${p}_thana_text`, t: "Police Station / City Corporation" },
  { k: `${p}_geo_district_id`, t: "District", type: "lookup", lookup: "geo_districts", help: "Empty: the home district." },
];
const hasAddr = (v: Vals, p: string) => ADDR_KEYS.some((k) => (v[`${p}_${k}`] ?? "").trim());
const addrChanged = (v: Vals, s: Vals, p: string) => ADDR_KEYS.some((k) => (v[`${p}_${k}`] ?? "") !== (s[`${p}_${k}`] ?? ""));
function addrBody(v: Vals, p: string): Record<string, string | null> {
  const b: Record<string, string | null> = {};
  for (const k of ADDR_KEYS) b[k] = (v[`${p}_${k}`] ?? "").trim() || null;
  b.line_en = [b.house_no, b.road_block, b.village].filter(Boolean).join(", ") || null;
  if (!b.geo_district_id) delete b.geo_district_id; // the server uses the home district
  return b;
}

const SERVICE_PDS: FieldDef[] = [
  { k: "employment_category", t: "Employment Status", type: "select", opts: [["General", "General"], ["ICT", "ICT"], ["Engineering", "Engineering"]] },
  { k: "pf_type", t: "Provident Fund Type", type: "select", opts: [["GPF", "GPF"], ["CPF", "CPF"]] },
  { k: "police_verification", t: "Police Verification Completed", type: "select", opts: [["yes", "Yes"], ["no", "No"]] },
  { k: "benevolent_no", t: "Benevolent No" },
];
const OFFICE: FieldDef[] = [
  { k: "office_mobile", t: "Office Mobile" },
  { k: "office_telephone", t: "Telephone No" },
  { k: "office_email", t: "Official Email Address" },
];
const ACCOUNTS: FieldDef[] = [
  { k: "salary_account", t: "Salary Account No.", help: "Stored encrypted; needs edit permission on payroll. Type a number only to add or replace it." },
  { k: "salary_branch", t: "Salary Account Branch" },
  { k: "cash_security", t: "Cash Security Account No", help: "Stored encrypted. Type a number only to add or replace it." },
];
const SURETY: FieldDef[] = [
  { k: "surety_name", t: "Surety Name" },
  { k: "surety_address", t: "Surety Address", type: "area" },
  { k: "surety_amount", t: "Surety Amount", type: "money" },
];
// Saved by PUT /employees/{id}/pds-details (surety_amount in taka -> poisha).
const DETAIL_KEYS = [
  "birth_place", "birth_certificate_no", "passport_no", "hobby", "extra_curricular", "father_mobile", "mother_mobile",
  "office_mobile", "office_telephone", "office_email", "police_verification", "benevolent_no", "employment_category",
  "pf_type", "surety_name", "surety_address", "surety_amount",
] as const;
const RAKUB = "Rajshahi Krishi Unnayan Bank";

/** Fields of this form, for Setup > Field help (screen "emp.emp"). */
export const EMPLOYEE_FORM_FIELDS = (): FieldDef[] => [
  ...PERSONAL, ...CONTACT, ...addrFields("perm", false), ...addrFields("mail", false), ...SERVICE_PDS, ...OFFICE, ...ACCOUNTS, ...SURETY,
];

const CORE = [
  "date_of_birth", "gender", "religion_id", "blood_group", "marital_status", "home_district_id",
  "nationality", "email", "mobile", "emergency_mobile", "languages",
] as const;
const NAME_KEYS = [
  "name_en", "name_bn", "first_name_en", "middle_name_en", "last_name_en", "father_name_en", "mother_name_en",
  "spouse_name_en",
] as const;

interface Appt {
  id: string;
  version: string;
  order_no: string;
  candidate_name_en: string;
  candidate_name_bn: string | null;
  father_name_en: string;
  address_text: string | null;
  class_id: string | null;
  designation_id: string | null;
  post_id: string | null;
  office_name_en: string;
  designation_name_en: string;
  post_name_en: string;
  class_name_en: string;
  join_by_date: string;
}

function fromRecord(r: EmpRecord): Vals {
  const v: Vals = {
    employee_no: r.employee_no,
    name_en: r.name?.name_en ?? "",
    name_bn: r.name?.name_bn ?? "",
    father_name_en: r.name?.father_name_en ?? "",
    mother_name_en: r.name?.mother_name_en ?? "",
    spouse_name_en: r.name?.spouse_name_en ?? "",
    first_name_en: r.name?.first_name_en ?? "",
    middle_name_en: r.name?.middle_name_en ?? "",
    last_name_en: r.name?.last_name_en ?? "",
    date_of_birth: r.date_of_birth ?? "",
    gender: r.gender ?? "",
    religion_id: r.religion_id ?? "",
    blood_group: r.blood_group ?? "",
    marital_status: r.marital_status ?? "",
    languages: (r.languages ?? []).join(", "),
    nid: "",
    etin: "",
    mobile: r.mobile ?? "",
    emergency_mobile: r.emergency_mobile ?? "",
    email: r.email ?? "",
    nationality: r.nationality ?? "",
    home_district_id: r.home_district_id ?? "",
    other_line: r.addresses?.other?.line_en ?? "",
    quota_type_id: "",
  };
  for (const [p, kind] of [["perm", "permanent"], ["mail", "mailing"]] as const) {
    const a = r.addresses?.[kind];
    // An address entered before the parts existed shows its whole line as the village / area.
    v[`${p}_village`] = a?.village ?? a?.line_en ?? "";
    v[`${p}_house_no`] = a?.house_no ?? "";
    v[`${p}_road_block`] = a?.road_block ?? "";
    v[`${p}_post_office`] = a?.post_office ?? "";
    v[`${p}_union_ward`] = a?.union_ward ?? "";
    v[`${p}_thana_text`] = a?.thana_text ?? a?.thana_name_en ?? "";
    v[`${p}_geo_district_id`] = a?.geo_district_id ?? "";
  }
  return v;
}

/** PDS details as form values (and the stored last 4 of the cash security account). */
function fromDetails(d: Record<string, unknown>): Vals {
  const v: Vals = {};
  for (const k of DETAIL_KEYS) {
    const raw = k === "surety_amount" ? d.surety_amount_poisha : d[k];
    v[k] = raw === null || raw === undefined ? "" : k === "surety_amount" ? String(Number(raw) / 100) : String(raw);
  }
  return v;
}

function coreValue(k: string, s: string): unknown {
  if (k === "languages") return s.split(",").map((x) => x.trim()).filter(Boolean);
  return s === "" ? null : s;
}

/** Saves NID / E-TIN, PDS details, accounts, quota and documents after the record exists
 * (start: the values when the form opened; only changed details are sent); returns problems. */
async function saveExtras(id: string, v: Vals, start: Vals, files: Record<string, File | null>): Promise<string[]> {
  const problems: string[] = [];
  const step = async (what: string, fn: () => Promise<unknown>) => {
    try {
      await fn();
    } catch (e) {
      problems.push(`${what}: ${readError(e).msg}`);
    }
  };
  // Design: Basic Pay on the joining form -> a draft Initial Salary fixation (grade and
  // step worked out from the amount; a second user issues it under Pay Fixation).
  if (v.basic_pay && v.joined_on)
    await step("Basic Pay", () =>
      api("/api/v1/registers/fix.fix", {
        method: "POST",
        body: { employee_id: id, fixation_kind: "initial", effective_from: v.joined_on, basic_poisha: Math.round(Number(v.basic_pay) * 100) },
      }),
    );
  if (v.nid) await step("NID", () => api(`/api/v1/employees/${id}/nid`, { method: "PUT", body: { value: v.nid } }));
  if (v.etin) await step("E-TIN", () => api(`/api/v1/employees/${id}/etin`, { method: "PUT", body: { value: v.etin } }));
  const details: Record<string, unknown> = {};
  for (const k of DETAIL_KEYS) {
    const now = (v[k] ?? "").trim();
    if (now === (start[k] ?? "")) continue;
    if (k === "surety_amount") details.surety_amount_poisha = now ? Math.round(Number(now) * 100) : null;
    else details[k] = now || null;
  }
  if (Object.keys(details).length)
    await step("Personal Data Sheet details", () => api(`/api/v1/employees/${id}/pds-details`, { method: "PUT", body: details }));
  if (v.salary_account)
    await step("Salary Account No.", () =>
      api(`/api/v1/employees/${id}/bank-accounts`, {
        method: "POST",
        body: { bank_name: RAKUB, branch_name: v.salary_branch || null, account_no: (v.salary_account ?? "").trim(), effective_from: v.joined_on || todayIso() },
      }),
    );
  if (v.cash_security)
    await step("Cash Security Account No", () => api(`/api/v1/employees/${id}/cash-security`, { method: "PUT", body: { value: (v.cash_security ?? "").trim() } }));
  if (v.quota_type_id)
    await step("Quota", () => api(`/api/v1/employees/${id}/quotas`, { method: "POST", body: { quota_type_id: v.quota_type_id } }));
  for (const [kind, title, setPath] of [
    ["photo", "Photo", "photo"],
    ["signature", "Signature", "signature"],
    ["nid", "NID Scan Copy", null],
  ] as const) {
    const file = files[kind];
    if (!file) continue;
    await step(title, async () => {
      const form = new FormData();
      form.append("file", file);
      form.append("doc_kind", kind);
      form.append("title", title);
      const doc = await upload<{ id: string }>(`/api/v1/employees/${id}/documents`, form);
      if (setPath) await api(`/api/v1/employees/${id}/${setPath}`, { method: "PUT", body: { document_id: doc.id } });
    });
  }
  return problems;
}

function FileField({ t, k, files, setFiles }: { t: string; k: string; files: Record<string, File | null>; setFiles: (f: Record<string, File | null>) => void }) {
  return (
    <Fld label={t} help="PDF, JPEG or PNG, up to 10 MB." htmlFor={"f_" + k}>
      <input id={"f_" + k} type="file" accept="image/png,image/jpeg,application/pdf" onChange={(e) => setFiles({ ...files, [k]: e.target.files?.[0] ?? null })} />
    </Fld>
  );
}

export function EmployeeForm({ row, onClose, onSaved }: { row: { id: string } | null; onClose: () => void; onSaved: () => void }) {
  const editing = row !== null;
  const [rec, setRec] = useState<EmpRecord | null>(null);
  const [vals, setVals] = useState<Vals>({ nationality: "Bangladeshi", marital_status: "single" });
  const [start, setStart] = useState<Vals>({});
  const [labels, setLabels] = useState<Vals>({});
  const [files, setFiles] = useState<Record<string, File | null>>({});
  const [errs, setErrs] = useState<Vals>({});
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);
  const [done, setDone] = useState(false);
  const [appts, setAppts] = useState<Appt[]>([]);
  const [effective, setEffective] = useState(todayIso());
  const [basicNow, setBasicNow] = useState("");
  const [cashLast4, setCashLast4] = useState("");
  useEffect(() => {
    if (!row) return;
    api<Page<{ basic_poisha: number }>>("/api/v1/registers/fix.fix", {
      query: { "f.employee.eq": row.id, "f.status.eq": "issued", sort: "-effective_from", page_size: 1 },
    })
      .then((p) => setBasicNow(p.items[0] ? moneyPoisha(p.items[0].basic_poisha) : ""))
      .catch(() => setBasicNow(""));
  }, [row]);

  useEffect(() => {
    if (row) {
      Promise.all([
        api<EmpRecord>(`/api/v1/employees/${row.id}`),
        api<Record<string, unknown>>(`/api/v1/employees/${row.id}/pds-details`).catch(() => ({}) as Record<string, unknown>),
      ])
        .then(([r, d]) => {
          setRec(r);
          const v = { ...fromRecord(r), ...fromDetails(d) };
          setVals(v);
          setStart(v);
          setCashLast4(typeof d.cash_security_account_last4 === "string" ? d.cash_security_account_last4 : "");
          const l: Vals = {};
          if (r.addresses?.permanent?.district_name_en) l.perm_geo_district_id = r.addresses.permanent.district_name_en;
          if (r.addresses?.mailing?.district_name_en) l.mail_geo_district_id = r.addresses.mailing.district_name_en;
          setLabels((s) => ({ ...s, ...l }));
        })
        .catch((e: unknown) => setMsg(readError(e).msg));
    } else {
      api<Page<Appt>>("/api/v1/appointments", { query: { "f.status.eq": "issued", page_size: 200, sort: "order_date" } })
        .then((p) => setAppts(p.items))
        .catch((e: unknown) => setMsg(readError(e).msg));
    }
  }, [row]);

  const appt = useMemo(() => appts.find((a) => a.id === vals.appointment_id), [appts, vals.appointment_id]);
  const set = (k: string, v: string, l?: string) => {
    setVals((s) => {
      const n = { ...s, [k]: v };
      if (k === "appointment_id") {
        const a = appts.find((x) => x.id === v);
        if (a) {
          n.name_en = n.name_en || a.candidate_name_en;
          n.name_bn = n.name_bn || (a.candidate_name_bn ?? "");
          n.father_name_en = n.father_name_en || a.father_name_en;
          n.perm_village = n.perm_village || (a.address_text ?? "");
          n.joined_on = n.joined_on || a.join_by_date;
          n.class_id = n.class_id || (a.class_id ?? "");
          n.designation_id = n.designation_id || (a.designation_id ?? "");
          n.post_id = n.post_id || (a.post_id ?? "");
        }
      }
      return n;
    });
    if (l !== undefined) setLabels((s) => ({ ...s, [k]: l }));
  };

  function check(): boolean {
    const need = [...PERSONAL, ...CONTACT].filter((f) => f.req && !(editing && f.k === "nid"));
    const missing: Vals = {};
    for (const f of need) if (!(vals[f.k] ?? "").trim()) missing[f.k] = "Required.";
    if (!(vals.perm_village ?? "").trim()) missing.perm_village = "Required.";
    if (hasAddr(vals, "mail") && !(vals.mail_village ?? "").trim()) missing.mail_village = "Required when the present address is given.";
    if ((vals.office_email ?? "").trim() && !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test((vals.office_email ?? "").trim())) missing.office_email = "Not an email address.";
    if (!editing) {
      if (!vals.appointment_id) missing.appointment_id = "Pick the issued appointment.";
      for (const k of ["class_id", "designation_id", "basic_pay", "joined_on"]) if (!(vals[k] ?? "").trim()) missing[k] = "Required.";
    }
    setErrs(missing);
    if (Object.keys(missing).length) setMsg("Please fill the required fields.");
    return !Object.keys(missing).length;
  }

  const help = useFieldHelp("emp.emp");

  async function saveNew() {
    if (!appt) return;
    const v = vals;
    const employee: Record<string, unknown> = {
      name: {
        name_en: v.name_en,
        name_bn: v.name_bn || null,
        father_name_en: v.father_name_en,
        mother_name_en: v.mother_name_en,
        spouse_name_en: v.spouse_name_en || null,
        first_name_en: v.first_name_en || null,
        middle_name_en: v.middle_name_en || null,
        last_name_en: v.last_name_en || null,
      },
      permanent_address: addrBody(v, "perm"),
      mailing_address: addrBody(v, hasAddr(v, "mail") ? "mail" : "perm"),
    };
    if (v.other_line) employee.other_address = { line_en: v.other_line };
    for (const k of CORE) {
      const val = coreValue(k, v[k] ?? "");
      if (val !== null && !(Array.isArray(val) && !val.length)) employee[k] = val;
    }
    const out = await api<{ employee: { id: string } }>(`/api/v1/appointments/${appt.id}/join`, {
      method: "POST",
      body: {
        version: appt.version,
        joined_on: v.joined_on,
        employee,
        class_id: v.class_id,
        designation_id: v.designation_id,
        post_id: v.post_id || undefined,
      },
    });
    return out.employee.id;
  }

  async function saveEdit(r: EmpRecord) {
    const v = vals;
    const changes: Record<string, unknown> = {};
    for (const k of CORE) if ((v[k] ?? "") !== (start[k] ?? "")) changes[k] = coreValue(k, v[k] ?? "");
    if (Object.keys(changes).length) {
      await api(`/api/v1/employees/${r.id}`, { method: "PATCH", body: { version: r.version, ...changes } });
    }
    const nameChanges: Record<string, unknown> = {};
    for (const k of NAME_KEYS) if ((v[k] ?? "") !== (start[k] ?? "")) nameChanges[k] = v[k] || null;
    if (Object.keys(nameChanges).length) {
      await api(`/api/v1/employees/${r.id}/name-changes`, { method: "POST", body: { effective_from: effective, ...nameChanges } });
    }
    for (const [kind, p] of [
      ["permanent", "perm"],
      ["mailing", "mail"],
    ] as const) {
      if (!addrChanged(v, start, p) || !(v[`${p}_village`] ?? "").trim()) continue;
      const body: Record<string, unknown> = addrBody(v, p);
      if (!r.addresses?.[kind] && !body.geo_district_id && r.home_district_id) body.geo_district_id = r.home_district_id;
      await api(`/api/v1/employees/${r.id}/address-changes`, { method: "POST", body: { kind, effective_from: effective, ...body } });
    }
    for (const [kind, line] of [["other", "other_line"]] as const) {
      if (!v[line] || v[line] === start[line]) continue;
      const body: Record<string, unknown> = { line_en: v[line] };
      // A first address of a kind is in the home district (one address box, as in the design).
      if (!start[line] && r.home_district_id) body.geo_district_id = r.home_district_id;
      {
        await api(`/api/v1/employees/${r.id}/address-changes`, { method: "POST", body: { kind, effective_from: effective, ...body } });
      }
    }
    return r.id;
  }

  async function save() {
    if (done) {
      onSaved();
      return;
    }
    if (!check()) return;
    setSaving(true);
    setMsg("");
    try {
      const id = editing ? (rec ? await saveEdit(rec) : null) : await saveNew();
      if (!id) return;
      const problems = await saveExtras(id, vals, editing ? start : {}, files);
      if (problems.length) {
        setDone(true);
        setMsg(`The employee was saved, but some items were not: ${problems.join(" · ")}. Press Close and fix them with Edit.`);
      } else onSaved();
    } catch (e) {
      const r = readError(e);
      const mapped: Vals = {};
      for (const [k, m] of Object.entries(r.fields)) mapped[k.replace(/^employee\.(name\.)?/, "")] = m;
      setErrs(mapped);
      setMsg(r.msg);
    } finally {
      setSaving(false);
    }
  }

  const input = (f: FieldDef, ro?: boolean) => (
    <FieldInput key={f.k} f={help[f.k] ? { ...f, help: help[f.k] } : f} v={vals[f.k] ?? ""} label={labels[f.k] ?? ""} err={errs[f.k]} ro={ro} set={(v, l) => set(f.k, v, l)} />
  );

  if (editing && !rec) {
    return (
      <Drawer title="Edit Employee Register" onClose={onClose} err={msg}>
        <p className="muted">Loading…</p>
      </Drawer>
    );
  }

  return (
    <Drawer
      title={editing ? "Edit Employee Register" : "New Employee Register"}
      onClose={done ? onSaved : onClose}
      onSubmit={save}
      saving={saving}
      err={msg}
      submitLabel={done ? "Close" : "Save"}
    >
      <Grid>
        {!editing ? (
          <>
            <Sec t="Appointment" />
            <Fld label="Issued appointment" req err={errs.appointment_id} wide htmlFor="f_appt" help={appts.length ? undefined : "No issued appointment is waiting. Issue one under Joining & Release › Appointment first."}>
              <select id="f_appt" value={vals.appointment_id ?? ""} onChange={(e) => set("appointment_id", e.target.value)} className={errs.appointment_id ? "bad" : ""}>
                <option value="">Select…</option>
                {appts.map((a) => (
                  <option key={a.id} value={a.id}>
                    {a.order_no} · {a.candidate_name_en} · {a.office_name_en}
                  </option>
                ))}
              </select>
            </Fld>
          </>
        ) : null}

        <Sec t="Personal" />
        {PERSONAL.map((f) => input(f.k === "employee_no" && !editing ? { ...f, help: undefined } : f, f.k === "employee_no"))}

        <Sec t="Identity and contact" />
        {CONTACT.map((f) =>
          input(
            editing && (f.k === "nid" || f.k === "etin")
              ? { ...f, help: (f.k === "nid" ? rec?.nid_last4 : rec?.etin_last4) ? `Stored, ends in ${f.k === "nid" ? rec?.nid_last4 : rec?.etin_last4}. Type a new value only to replace it.` : f.help }
              : f,
          ),
        )}
        {editing ? (
          <Fld label="Name / address change effective from" htmlFor="f_eff" help="Used only when a name or an address is changed; the old value is kept in history.">
            <input id="f_eff" type="date" value={effective} onChange={(e) => setEffective(e.target.value)} />
          </Fld>
        ) : null}

        <Sec t="Permanent Address" />
        {addrFields("perm", editing).map((f) => input(f))}
        <Sec t="Present Address" />
        {addrFields("mail", editing).map((f) => input(f))}

        <Sec t="Service" />
        {editing && rec ? (
          <>
            <Show label="Employee Class" v={rec.class?.name_en} />
            <Show label="Designation" v={rec.posting?.designation_name_en} />
            <Show label="Post" v={rec.posting?.post_name_en} />
            <Show label="Grade" v={rec.posting?.grade_no ?? ""} />
            <Show label="Basic Pay" v={basicNow} />
            <Show label="Place of Posting" v={rec.posting?.office_name_en} />
            <Show label="Posted Since" v={fmtD(rec.posting?.effective_from)} />
            <Show label="Date of Joining" v={fmtD(rec.joining_date)} />
            <Show label="Date of PRL" v={fmtD(rec.prl_start_date)} />
            <Show label="Date of Retirement" v={fmtD(rec.retirement_date)} />
            <Show label="Employee Status" v={rec.status?.name_en} />
          </>
        ) : (
          <>
            {input({ k: "class_id", t: "Employee Class", type: "lookup", lookup: "employee_classes", req: true })}
            {input({ k: "designation_id", t: "Designation", type: "lookup", lookup: "designations", req: true })}
            {input({ k: "post_id", t: "Post", type: "lookup", lookup: "posts" })}
            <Show label="Grade" v="From the designation and basic pay" />
            {input({ k: "basic_pay", t: "Basic Pay", type: "money", req: true })}
            <Show label="Place of Posting" v={appt?.office_name_en ?? ""} />
            <Show label="Posted Since" v={fmtD(vals.joined_on)} />
            {input({ k: "joined_on", t: "Date of Joining", type: "date", req: true })}
            <Show label="Date of PRL" v="Filled automatically from date of birth" />
            <Show label="Date of Retirement" v="Filled automatically from date of birth" />
            <Show label="Employee Status" v="Employed" />
          </>
        )}
        {input({ k: "quota_type_id", t: "Quota", type: "lookup", lookup: "quota_types", help: editing && rec?.quotas.length ? `Now: ${rec.quotas.map((q) => q.name_en).join(", ")}. Pick one to add.` : undefined })}

        {SERVICE_PDS.map((f) => input(f))}

        <Sec t="Office contact" />
        {OFFICE.map((f) => input(f))}

        <Sec t="Accounts" />
        {ACCOUNTS.map((f) => input(f.k === "cash_security" && cashLast4 ? { ...f, help: `Stored, ends in ${cashLast4}. Type a new number only to replace it.` } : f))}

        <Sec t="Surety" />
        {SURETY.map((f) => input(f))}

        <Sec t="Documents" />
        <FileField t="Photo" k="photo" files={files} setFiles={setFiles} />
        <FileField t="Signature" k="signature" files={files} setFiles={setFiles} />
        <FileField t="NID Scan Copy" k="nid" files={files} setFiles={setFiles} />
      </Grid>
    </Drawer>
  );
}
