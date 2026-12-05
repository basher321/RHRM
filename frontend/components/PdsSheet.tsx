"use client";

// Personal Data Sheet (spec 46): the old HR system's 4-part PDS, same order and labels,
// from GET /api/v1/employees/{id}/pds. Empty values print empty, as on the old sheet.

import { useEffect, useState, type ReactNode } from "react";
import { api } from "@/lib/api";
import { readError } from "@/lib/errors";
import { fmtD, fmtTs, moneyPoisha } from "@/lib/format";
import { useSession } from "@/lib/session";
import { Dialog } from "./Form";
import { CoHead } from "./PrintPreview";
import type { EmpRecord } from "./employee/types";

type Obj = Record<string, unknown>;
interface Pds {
  employee: EmpRecord;
  department: string | null;
  present_place_since: string | null;
  details: Obj;
  secrets: { nid: string | null; etin: string | null; salary_account: string | null; cash_security_account: string | null };
  pf_number: string | null;
  addresses: { permanent: Obj | null; present: Obj | null };
  spouses: Obj[];
  children: Obj[];
  education: Obj[];
  trainings: Obj[];
  career: { transfer: Obj[]; promotion: Obj[]; reward: Obj[]; punishment: Obj[]; lien: Obj[] };
}

const s = (v: unknown): string => (v === null || v === undefined ? "" : String(v));
const d = (v: unknown): string => (v ? fmtD(String(v)) : "");
const cap = (v: unknown): string => s(v).replace(/_/g, " ").replace(/^\w/, (c) => c.toUpperCase());
const yn = (v: unknown): string => (v === true || v === "yes" ? "Yes" : v === false || v === "no" ? "No" : "");
const money = (v: unknown): string => (typeof v === "number" ? moneyPoisha(v) : "");

const H = ({ t }: { t: string }) => <h3 style={{ fontSize: 14, margin: "14px 0 4px", borderBottom: "1px solid #333" }}>{t}</h3>;

/** Two label : value pairs per row, like the old sheet. */
function Pairs({ rows }: { rows: [string, ReactNode][] }) {
  const lines: [string, ReactNode][][] = [];
  for (let i = 0; i < rows.length; i += 2) lines.push(rows.slice(i, i + 2));
  return (
    <table style={{ width: "100%", fontSize: 11.5 }}>
      <tbody>
        {lines.map((line, i) => (
          <tr key={i}>
            {line.map(([k, v], j) => (
              <Pair key={j} k={k} v={v} />
            ))}
            {line.length === 1 ? <td colSpan={2} /> : null}
          </tr>
        ))}
      </tbody>
    </table>
  );
}
function Pair({ k, v }: { k: string; v: ReactNode }) {
  return (
    <>
      <th style={{ width: "20%", textAlign: "left", verticalAlign: "top" }}>{k}</th>
      <td style={{ width: "30%", verticalAlign: "top" }}>: {v}</td>
    </>
  );
}

function Table({ cols, rows, empty }: { cols: string[]; rows: ReactNode[][]; empty?: string }) {
  return (
    <table style={{ width: "100%", fontSize: 10.5 }}>
      <thead>
        <tr>
          {cols.map((c) => (
            <th key={c}>{c}</th>
          ))}
        </tr>
      </thead>
      <tbody>
        {rows.length ? (
          rows.map((r, i) => (
            <tr key={i}>
              {r.map((x, j) => (
                <td key={j}>{x}</td>
              ))}
            </tr>
          ))
        ) : (
          <tr>
            <td colSpan={cols.length}>{empty ?? ""}</td>
          </tr>
        )}
      </tbody>
    </table>
  );
}

function address(a: Obj | null): [string, ReactNode][] {
  return [
    ["Village", s(a?.village) || s(a?.line_en)],
    ["House No", s(a?.house_no)],
    ["Road/Block/Sector", s(a?.road_block)],
    ["Post Office", s(a?.post_office)],
    ["Union/Ward No.", s(a?.union_ward)],
    ["Police Station/City Corporation", s(a?.thana)],
    ["District", s(a?.district)],
    ["Division", s(a?.division)],
  ];
}

function result(e: Obj): string {
  if (typeof e.gpa_x100 === "number") return (e.gpa_x100 / 100).toFixed(2);
  return s(e.result_text);
}

export function PdsSheet({ employeeId, onClose }: { employeeId: string; onClose: () => void }) {
  const { me } = useSession();
  const [p, setP] = useState<Pds | null>(null);
  const [err, setErr] = useState("");

  useEffect(() => {
    api<Pds>(`/api/v1/employees/${employeeId}/pds`)
      .then(setP)
      .catch((e) => setErr(readError(e).msg));
  }, [employeeId]);

  let body: ReactNode = <p className="muted">{err || "Loading…"}</p>;
  if (p) {
    const e = p.employee;
    const x = p.details;
    const quotas = e.quotas ?? [];
    const ff = quotas.some((q) => /freedom/i.test(q.name_en));
    const other = quotas.filter((q) => !/freedom/i.test(q.name_en)).map((q) => q.name_en);
    const place = [p.department, e.posting?.office_name_en].filter(Boolean).join(", ");
    body = (
      <>
        <div style={{ display: "flex", justifyContent: "space-between", alignItems: "flex-start", gap: 12 }}>
          <div style={{ flex: 1 }}>
            <CoHead />
          </div>
          {e.photo_document_id ? <img src={`/api/v1/documents/${e.photo_document_id}/content`} alt="" style={{ maxHeight: 96, maxWidth: 80, objectFit: "contain" }} /> : null}
        </div>

        <H t="Personal Information" />
        <Pairs
          rows={[
            ["Employee PIN/Personnel No.", e.employee_no],
            ["Nationality", s(e.nationality)],
            ["Name (In English)", s(e.name?.name_en)],
            ["Name (In Bengali)", s(e.name?.name_bn)],
            ["Father's Name", s(e.name?.father_name_en)],
            ["Mother's Name", s(e.name?.mother_name_en)],
            ["Father's Contact No.", s(x.father_mobile)],
            ["Mother's Contact No.", s(x.mother_mobile)],
            ["Birth Place", s(x.birth_place)],
            ["Date of Birth", d(e.date_of_birth)],
            ["Gender", cap(e.gender)],
            ["Religion", s(e.religion_name_en)],
            ["Blood Group", s(e.blood_group)],
            ["Home District", s(e.home_district_name_en)],
            ["NID No.", s(p.secrets.nid)],
            ["Birth Certificate No.", s(x.birth_certificate_no)],
            ["Marital Status", cap(e.marital_status)],
            ["Hobby", s(x.hobby)],
            ["Personal Mobile.", s(e.mobile)],
            ["Emergency Contact No.", s(e.emergency_mobile)],
            ["Passport No.", s(x.passport_no)],
            ["e-TIN No.", s(p.secrets.etin)],
            ["Personal Email Address", s(e.email)],
          ]}
        />

        <H t="Permanent Address" />
        <Pairs rows={address(p.addresses.permanent)} />
        <H t="Present Address" />
        <Pairs rows={address(p.addresses.present)} />

        <H t="Professional Information" />
        <Pairs
          rows={[
            ["Personal File No", s(e.personal_file_no)],
            ["Designation", s(e.posting?.designation_name_en)],
            ["Currently Working As", s(e.class?.name_en)],
            ["Joining Date in the bank", d(e.joining_date)],
            ["Joining Designation", s(x.joining_designation_text)],
            ["Joining Scale", s(x.joining_scale_text)],
            ["Present Place of Posting", place],
            ["Joining Date at Present Place", d(p.present_place_since ?? e.posting?.effective_from)],
            ["Last Promotion Date", d(x.last_promotion_date)],
            ["Promotion Date As Officer", d(x.officer_promotion_date)],
            ["Freedom Fighter (Self)", quotas.length || ff ? (ff ? "Yes" : "No") : ""],
            ["Quota Availed", other.length ? other.join(", ") : quotas.length ? "No" : ""],
            ["PRL Start Date", d(e.prl_start_date)],
            ["Date of Retirement", d(e.retirement_date)],
            ["Employee Status", s(e.status?.name_en)],
            ["Employment Status", s(x.employment_category)],
            ["Provident Fund Type", s(x.pf_type)],
            ["Date of Job Confirmation", d(e.confirmation_date)],
            ["Police Verification Completed", yn(x.police_verification)],
            ["Present Salary Scale", s(x.present_scale_text)],
            ["Present Basic Pay", money(x.present_basic_poisha)],
            ["Benevolent No", s(x.benevolent_no)],
            ["Date of Last Increment", d(x.last_increment_date)],
            ["GPF Number", s(p.pf_number)],
            ["GPF Subscription Rate (%)", s(x.pf_rate_text).replace(/\s*%$/, "")],
            ["Surety Name", s(x.surety_name)],
            ["Surety Address", s(x.surety_address)],
            ["Surety Amount", money(x.surety_amount_poisha)],
            ["Cash Security Account No", s(p.secrets.cash_security_account)],
            ["Office Mobile", s(x.office_mobile)],
            ["Telephone No", s(x.office_telephone)],
            ["Official Email Address", s(x.office_email)],
          ]}
        />

        <div style={{ breakBefore: "page" }} />
        <Pairs rows={[["Salary Account No.", s(p.secrets.salary_account)]]} />
        <Pairs rows={[["Extra Curriculum", s(x.extra_curricular)]]} />

        <H t="Banking Diploma" />
        <Pairs
          rows={[
            ["Diploma Part-1", s(x.jaibb_text)],
            ["Diploma Part-2", s(x.daibb_text)],
            ["Enrollment No", s(x.jaibb_enrollment_no)],
            ["Enrollment No", s(x.daibb_enrollment_no)],
            ["Roll No", s(x.jaibb_roll_no)],
            ["Roll No", s(x.daibb_roll_no)],
            ["Passing Year", s(x.jaibb_year_text)],
            ["Passing Year", s(x.daibb_year_text)],
            ["Passing Month", s(x.jaibb_month_text)],
            ["Passing Month", s(x.daibb_month_text)],
          ]}
        />

        <H t="Study Permission Given By Bank" />
        <Pairs
          rows={[
            ["Approval Authority", s(x.study_permission_authority)],
            ["Letter Reference No", s(x.study_permission_ref_no)],
            ["Issuing Date", d(x.study_permission_date)],
            ["Degree/Diploma/Course", s(x.study_permission_course)],
            ["Field Experience", s(x.field_experience_years)],
          ]}
        />

        <div style={{ breakBefore: "page" }} />
        <H t="Spouse Information" />
        <Table
          cols={["Name", "Gender", "Father's Name", "Mother's Name", "Date of Birth", "Relation", "National ID No.", "Contact No.", "Present Address", "Organization", "Organization Address", "Designation/ Profession"]}
          rows={p.spouses.map((r) => [s(r.name_en), cap(r.gender), s(r.father_name), s(r.mother_name), d(r.date_of_birth), cap(r.relation), s(r.nid), s(r.mobile), s(r.address), s(r.organisation), s(r.organisation_address), s(r.designation_text)])}
        />
        <H t="Children Information" />
        <Table
          cols={["Child Name", "Gender", "Nationality", "Country Residence", "National ID No.", "Birth Cert. No.", "Date of Birth", "Disable", "Last Education Qualification"]}
          rows={p.children.map((r) => [s(r.name_en), cap(r.gender), s(r.nationality), s(r.country_of_residence), s(r.nid), s(r.birth_certificate_no), d(r.date_of_birth), yn(r.is_disabled), s(r.last_qualification)])}
        />
        <H t="Education Information" />
        <Table
          cols={["Examination Name", "Group/Subject", "Board/University", "Institution Name", "Duration in Years", "Result", "Session", "Exam Roll"]}
          rows={p.education.map((r) => [s(r.exam_name), s(r.group_subject), s(r.board_university), s(r.institution), s(r.duration_years), result(r), s(r.session_text) || s(r.passing_year), s(r.exam_roll)])}
        />
        <H t="Training/Workshop/Seminar Information" />
        <Table
          cols={["Training/ Workshop/ Seminar", "Title", "Start Date", "End Date", "Institution's Name", "Duration in Days", "Evaluation"]}
          rows={p.trainings.map((r) => [s(r.course_title), s(r.title_text), d(r.from_date), d(r.to_date), s(r.institute_text), s(r.duration_value) || s(r.duration_text), s(r.evaluation)])}
        />

        <div style={{ breakBefore: "page" }} />
        <H t="Deputation Information" />
        <Table
          cols={["Lien From/To Organization", "Posting at Bank Before/After Lien", "From Date", "To Date", "Lien Ref. Date"]}
          rows={p.career.lien.map((r) => [s(r.from_text), s(r.to_text), d(r.event_date), d(r.joining_date), d(r.ref_date)])}
          empty="No Lien Data Found"
        />
        <H t="Transfer Information" />
        <Table
          cols={["Transfer From", "Transfer To", "Transferred As", "Release Date", "Release Ref. No", "Joining Date", "Joining Ref. No"]}
          rows={p.career.transfer.map((r) => [s(r.from_text), s(r.to_text), s(r.as_text), d(r.release_date), s(r.release_ref_no), d(r.joining_date), s(r.ref_no)])}
          empty="No Transfer Data Found"
        />
        <H t="Promotion History" />
        <Table
          cols={["From Designation", "To Designation", "Promotion Date", "Promotion Ref. No"]}
          rows={p.career.promotion.map((r) => [s(r.from_text), s(r.to_text), d(r.event_date), s(r.ref_no)])}
          empty="No Promotion Data Found"
        />
        <H t="Reward Information" />
        <Table
          cols={["Rewarded For", "Reward Description", "Reward Date", "Rewarded By", "Reward Ref. No"]}
          rows={p.career.reward.map((r) => [s(r.cause_text), s(r.description), d(r.event_date), s(r.authority_text), s(r.ref_no)])}
          empty="No Reward Informaton Found"
        />
        <H t="Punishment Information" />
        <Table
          cols={["Punished For", "Punishment Description", "Punishment Ref. Date", "Punishment Ref. Authority", "Punishment Ref. No"]}
          rows={p.career.punishment.map((r) => [s(r.cause_text), s(r.description), d(r.ref_date), s(r.authority_text), s(r.ref_no)])}
          empty="No Punishment Informaton Found"
        />
        <p style={{ marginTop: 16, fontStyle: "italic", fontSize: 11 }}>
          আমি এই মর্মে অঙ্গীকার করিতেছি যে, উল্লিখিত বিবরণী আমার জানামতে নির্ভুল এবং সত্য। উপরোক্ত বিবরণের মধ্যে যদি কোন অসত্য অথবা অসমাপ্ত বিবরণ প্রমাণিত হয়, তবে রাজশাহী কৃষি উন্নয়ন ব্যাংকের একজন কর্মকর্তা/কর্মচারি হিসাবে ব্যাংক প্রদত্ত আইনানুগ যেকোন ব্যবস্থা মেনে নিতে বাধ্য থাকিব।
        </p>
        <div style={{ display: "flex", justifyContent: "flex-end", marginTop: 40 }}>
          <div style={{ textAlign: "center" }}>
            {e.signature_document_id ? <img src={`/api/v1/documents/${e.signature_document_id}/content`} alt="" style={{ maxHeight: 50 }} /> : null}
            <div style={{ borderTop: "1px solid #333", padding: "4px 30px 0", fontWeight: 700 }}>Signature</div>
          </div>
        </div>
        <div style={{ marginTop: 18, color: "#666", fontSize: 10.5, borderTop: "1px solid #ddd", paddingTop: 6 }}>
          Printed on {fmtTs(new Date().toISOString())} · Operator ID: {me.user.username} · System generated document
        </div>
      </>
    );
  }

  return (
    <Dialog
      title="Personal Data Sheet"
      onClose={onClose}
      acts={
        <button className="btn" disabled={!p} onClick={() => window.print()}>
          Print / Save as PDF
        </button>
      }
    >
      <div className="paper" id="docpaper">
        <div className="pc">
          <h2 style={{ fontSize: 18, textAlign: "center", margin: "0 0 8px" }}>Personal Data Sheet</h2>
          {body}
        </div>
      </div>
    </Dialog>
  );
}
