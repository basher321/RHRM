"use client";

// Employee 360 (e360() in the design): people list on the left; in the middle the "Ask"
// box, the employee heading and the numbered points (one per module) grouped like the
// sidebar; on the right "Waiting for you" and "Live activity". Each point shows the
// employee's rows from every connected register, with a printable document.

import Link from "next/link";
import { useCallback, useEffect, useMemo, useState, type FormEvent, type ReactNode } from "react";
import { api, type Page } from "@/lib/api";
import { useCompany, pageHref } from "@/lib/company";
import { readError } from "@/lib/errors";
import { fmtD, fmtTs, initials } from "@/lib/format";
import { GROUPS, MODS, type Module } from "@/lib/modules";
import { REGISTERS } from "@/lib/registers";
import { useSession } from "@/lib/session";
import { Dialog } from "./Form";
import { PdsSheet } from "./PdsSheet";
import { CoHead, SignRow } from "./PrintPreview";
import { cellText, type RegisterDef, type Row } from "./Register";
import { Head, Pill } from "./Screen";
import type { EmpRecord } from "./employee/types";

interface Person {
  id: string;
  employee_no: string;
  name_en: string;
  name_bn: string | null;
  designation_short_name: string | null;
  office_name_en: string | null;
}

interface Block {
  t: string;
  key?: string;
  cols: string[];
  rows: string[][];
  kv?: boolean;
}

interface Section {
  m: Module;
  no: number;
  ok: boolean;
  blocks: Block[];
  count: number;
  pending: boolean;
}

interface Bubble {
  q: string;
  a: string;
}

const AV = ["#4f46e5", "#0891b2", "#059669", "#d97706", "#db2777", "#7c3aed"];
const avCol = (n: string) => AV[(n.charCodeAt(0) + n.length) % 6];
const CAT: Record<string, string> = { Order: "#1d5fa8", Letter: "#0f6b4f", Certificate: "#9a6200", Form: "#5b3fa0", Statement: "#3d4a45", Notice: "#b42318" };
const SIGN: Record<string, string[]> = {
  Form: ["Employee signature", "Verified by HRD", "Approved by"],
  Statement: ["Prepared by", "Checked by"],
};

const regsOf = (m: Module): [string, RegisterDef][] =>
  m.items.flatMap((it): [string, RegisterDef][] => {
    const key = `${m.id}.${it.id}`;
    const def = REGISTERS[key];
    return def?.emp?.length ? [[key, def]] : [];
  });

const modHit = (m: Module, f: string) => (m.t + " " + m.items.map((i) => i.t).join(" ")).toLowerCase().includes(f);

async function rowsFor(def: RegisterDef, id: string): Promise<Row[]> {
  const seen = new Map<string, Row>();
  for (const f of def.emp ?? []) {
    const p = await api<Page<Row>>(def.url, { query: { [`f.${f}.eq`]: id, page_size: 200 } });
    for (const r of p.items) seen.set(String(r.id), r);
  }
  return [...seen.values()];
}

function empBlock(e: EmpRecord): Block {
  const kv: [string, string][] = [
    ["Employee ID", e.employee_no],
    ["Personal File No", e.personal_file_no],
    ["Name (English)", e.name?.name_en ?? ""],
    ["Name (Bengali)", e.name?.name_bn ?? ""],
    ["Father's Name", e.name?.father_name_en ?? ""],
    ["Mother's Name", e.name?.mother_name_en ?? ""],
    ["Date of Birth", fmtD(e.date_of_birth)],
    ["Mobile", e.mobile ?? ""],
    ["Employee Class", e.class?.name_en ?? ""],
    ["Designation", e.posting?.designation_name_en ?? ""],
    ["Post", e.posting?.post_name_en ?? ""],
    ["Place of Posting", e.posting?.office_name_en ?? ""],
    ["Posted Since", fmtD(e.posting?.effective_from)],
    ["Date of Joining", fmtD(e.joining_date)],
    ["Date of PRL", fmtD(e.prl_start_date)],
    ["Date of Retirement", fmtD(e.retirement_date)],
    ["Employee Status", e.status?.name_en ?? ""],
  ];
  return { t: "Employee Register", key: "emp.emp", cols: kv.map((x) => x[0]), rows: [kv.map((x) => x[1])], kv: true };
}

async function buildSections(e: EmpRecord, can: (r: string, a: string) => boolean): Promise<Section[]> {
  return Promise.all(
    MODS.map(async (m, i): Promise<Section> => {
      const no = i + 1;
      if (m.id === "emp") return { m, no, ok: true, blocks: [empBlock(e)], count: 1, pending: false };
      const regs = regsOf(m);
      if (!regs.length) return { m, no, ok: true, blocks: [], count: 0, pending: true };
      const blocks: Block[] = [];
      let ok = true;
      for (const [key, def] of regs) {
        if (!can(def.resource, "view")) {
          ok = false;
          continue;
        }
        try {
          const rows = await rowsFor(def, e.id);
          const status = def.status ?? ((r: Row) => (typeof r.status === "string" ? r.status : ""));
          const statusTitle = def.statusTitle ?? "Status";
          // Some registers already list their own Status column; don't add a second one.
          const addStatus = !def.cols.some((c) => c.t === statusTitle);
          blocks.push({
            t: def.title,
            key,
            cols: [...def.cols.map((c) => c.t), ...(addStatus ? [statusTitle] : [])],
            rows: rows.map((r) => [...def.cols.map((c) => cellText(c, r)), ...(addStatus ? [status(r)] : [])]),
          });
        } catch {
          ok = false;
        }
      }
      return { m, no, ok, blocks, count: blocks.reduce((a, b) => a + b.rows.length, 0), pending: false };
    }),
  );
}

function DocPaper({ title, cat, who, blocks, onClose }: { title: string; cat: string; who: string; blocks: Block[]; onClose: () => void }) {
  const CO = useCompany();
  const { me } = useSession();
  const c = CAT[cat] ?? "#333";
  const today = new Date().toISOString().slice(0, 10);
  const ref = `${CO.short}/HRD/${title.replace(/\W+/g, "-").toUpperCase().slice(0, 24)}/${today.slice(0, 4)}`;
  return (
    <Dialog
      title="Document"
      onClose={onClose}
      acts={
        <button className="btn" onClick={() => window.print()}>
          Print / Save as PDF
        </button>
      }
    >
      <div className="paper" id="docpaper" style={{ borderTop: `6px solid ${c}` }}>
        <div className="pc">
          <CoHead />
          <div style={{ display: "flex", justifyContent: "space-between", gap: 12, flexWrap: "wrap", alignItems: "center" }}>
            <div style={{ color: "#555" }}>Ref: {ref}</div>
            <div style={{ textAlign: "right" }}>
              <span style={{ background: c, color: "#fff", padding: "3px 10px", borderRadius: 3, fontWeight: 700, letterSpacing: ".08em", textTransform: "uppercase", fontSize: 11 }}>
                {cat}
              </span>{" "}
              <span style={{ color: "#555" }}>Date: {fmtD(today)}</span>
            </div>
          </div>
          <h2 style={{ fontSize: 20, textAlign: "center", margin: "18px 0 2px", color: c }}>{title}</h2>
          <p style={{ marginTop: 14 }}>
            <b>Employee:</b> {who}
          </p>
          {blocks.map((b) =>
            b.kv ? (
              <table key={b.t} style={{ width: "100%" }}>
                <tbody>
                  {b.cols.map((k, i) => (
                    <tr key={i}>
                      <th style={{ width: "36%", textAlign: "left" }}>{k}</th>
                      <td>{b.rows[0]?.[i] || "-"}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            ) : (
              <div key={b.t}>
                <h3 style={{ fontSize: 13, margin: "14px 0 4px" }}>{b.t}</h3>
                {b.rows.length ? (
                  <table style={{ width: "100%", fontSize: b.cols.length > 9 ? 9 : 11 }}>
                    <thead>
                      <tr>
                        {b.cols.map((x, i) => (
                          <th key={i}>{x}</th>
                        ))}
                      </tr>
                    </thead>
                    <tbody>
                      {b.rows.map((r, i) => (
                        <tr key={i}>
                          {r.map((x, j) => (
                            <td key={j}>{x}</td>
                          ))}
                        </tr>
                      ))}
                    </tbody>
                  </table>
                ) : (
                  <p>No records.</p>
                )}
              </div>
            ),
          )}
          <SignRow slots={SIGN[cat] ?? SIGN.Statement ?? []} />
          <div style={{ marginTop: 18, color: "#666", fontSize: 10.5, borderTop: "1px solid #ddd", paddingTop: 6 }}>
            Printed on {fmtTs(new Date().toISOString())} · Operator ID: {me.user.username} · System generated document
          </div>
        </div>
      </div>
    </Dialog>
  );
}

function SectionCard({ sc, onDoc }: { sc: Section; onDoc: (title: string, cat: string, blocks: Block[]) => void }) {
  return (
    <section className="card" id={`sec-${sc.no}`}>
      <div className="head">
        <h3>
          {sc.no}. {sc.m.t}
        </h3>
        <div className="acts">
          <span className={`pill ${sc.count ? "o" : ""}`}>{sc.ok ? `${sc.count} record${sc.count === 1 ? "" : "s"}` : "No access"}</span>
          {sc.ok && sc.blocks.length ? (
            <button className="btn sm" onClick={() => onDoc(sc.m.t, "Statement", sc.blocks)}>
              Document for this point
            </button>
          ) : null}
        </div>
      </div>
      {!sc.ok ? <p className="muted">Your role cannot read this module.</p> : null}
      {sc.pending ? <p className="muted">This point fills in once the {sc.m.t} module is connected.</p> : null}
      {sc.blocks.map((b, bi) => (
        <div key={b.t}>
          <div className="head" style={{ marginTop: 12 }}>
            <h4 style={{ margin: 0 }}>
              {sc.no}.{bi + 1} {b.t}
            </h4>
            <div className="acts">
              {b.key ? (
                <Link className="btn sm" href={pageHref("crud:" + b.key)}>
                  Open register
                </Link>
              ) : null}
              <button className="btn sm" onClick={() => onDoc(b.kv ? "Employee Information Sheet" : b.t, b.kv ? "Form" : "Statement", [b])}>
                {b.kv ? "Information sheet" : "Document"}
              </button>
            </div>
          </div>
          {b.kv ? (
            <div className="fg">
              {b.cols.map((c, i) => (
                <div className="fld" key={i}>
                  <label>{c}</label>
                  <div>{b.rows[0]?.[i] || "-"}</div>
                </div>
              ))}
            </div>
          ) : !b.rows.length ? (
            <p className="muted">No records for this employee.</p>
          ) : (
            <div className="tw">
              <table>
                <thead>
                  <tr>
                    {b.cols.map((c, i) => (
                      <th key={i}>{c}</th>
                    ))}
                  </tr>
                </thead>
                <tbody>
                  {b.rows.map((r, i) => (
                    <tr key={i}>
                      {r.map((x, j) => (
                        <td key={j}>{j === r.length - 1 && x ? <Pill v={x[0]?.toUpperCase() + x.slice(1)} /> : x}</td>
                      ))}
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </div>
      ))}
    </section>
  );
}

interface InboxRow {
  id: string;
  resource_code: string;
  action: string;
  maker_username: string | null;
  created_at: string;
}
interface AuditRow {
  username: string | null;
  table_name: string;
  action: string;
  occurred_at: string;
}

function SideRight() {
  const { can } = useSession();
  const [inbox, setInbox] = useState<Page<InboxRow> | null>(null);
  const [audit, setAudit] = useState<AuditRow[] | null>(null);
  useEffect(() => {
    api<Page<InboxRow>>("/api/v1/approvals/inbox", { query: { page_size: 4 } })
      .then(setInbox)
      .catch(() => setInbox(null));
    if (can("audit_trail", "view"))
      api<Page<AuditRow>>("/api/v1/audit/log", { query: { page_size: 6 } })
        .then((p) => setAudit(p.items))
        .catch(() => setAudit(null));
  }, [can]);
  return (
    <>
      <div className="card">
        <div className="head">
          <h3>Waiting for you</h3>
          <span className={`pill ${inbox?.total ? "w" : ""}`}>{inbox?.total ?? 0}</span>
        </div>
        <div style={{ marginTop: 6 }}>
          {inbox?.items.length ? (
            inbox.items.map((x) => (
              <div className="ap" key={x.id}>
                <div>
                  <b>
                    {x.resource_code.replace(/_/g, " ")} · {x.action}
                  </b>
                  <small>
                    {x.maker_username ?? ""} · {fmtTs(x.created_at)}
                  </small>
                </div>
              </div>
            ))
          ) : (
            <p className="muted">Nothing is waiting.</p>
          )}
        </div>
      </div>
      {audit ? (
        <div className="card">
          <div className="head">
            <h3>Live activity</h3>
          </div>
          <ul className="tl" style={{ marginTop: 6 }}>
            {audit.map((a, i) => (
              <li key={i}>
                <i />
                <div>
                  {a.action} · {a.table_name.replace(/^hr\./, "").replace(/_/g, " ")}
                  <small>
                    {fmtTs(a.occurred_at)} · {a.username ?? ""}
                  </small>
                </div>
              </li>
            ))}
          </ul>
        </div>
      ) : null}
    </>
  );
}

export function E360() {
  const { can } = useSession();
  const [pf, setPf] = useState("");
  const [people, setPeople] = useState<Page<Person> | null>(null);
  const [cmd, setCmd] = useState("");
  const [log, setLog] = useState<Bubble[]>([]);
  const [cands, setCands] = useState<Person[]>([]);
  const [sel, setSel] = useState<string | null>(null);
  const [rec, setRec] = useState<EmpRecord | null>(null);
  const [secs, setSecs] = useState<Section[] | null>(null);
  const [pt, setPt] = useState<number | "all" | null>(null);
  const [grp, setGrp] = useState("g1");
  const [doc, setDoc] = useState<{ title: string; cat: string; blocks: Block[] } | null>(null);
  const [err, setErr] = useState("");
  const [pds, setPds] = useState<string | null>(null);

  useEffect(() => {
    let alive = true;
    const t = window.setTimeout(() => {
      api<Page<Person>>("/api/v1/employees", { query: { q: pf.trim(), page_size: 50, sort: "name" } })
        .then((p) => alive && setPeople(p))
        .catch(() => alive && setPeople(null));
    }, 250);
    return () => {
      alive = false;
      window.clearTimeout(t);
    };
  }, [pf]);

  const open = useCallback(
    async (id: string, point: number | null = null) => {
      setSel(id);
      setPt(point);
      setRec(null);
      setSecs(null);
      setErr("");
      try {
        const r = await api<EmpRecord>(`/api/v1/employees/${id}`);
        setRec(r);
        setSecs(await buildSections(r, can));
      } catch (e) {
        setErr(readError(e).msg);
      }
    },
    [can],
  );

  async function ask(q: string) {
    const text = q.trim();
    if (!text) return;
    const toks = text.toLowerCase().split(/\s+/).filter(Boolean);
    const find = async (t: string[]) => (await api<Page<Person>>("/api/v1/employees", { query: { q: t.join(" "), page_size: 20 } })).items;
    let emps: Person[] = [];
    let flt = "";
    try {
      emps = await find(toks);
      for (let k = toks.length - 1; k >= 1 && !emps.length; k--) {
        const f = toks.slice(k).join(" ");
        if (!MODS.some((m) => modHit(m, f))) continue;
        const c = await find(toks.slice(0, k));
        if (c.length) {
          emps = c;
          flt = f;
        }
      }
    } catch (e) {
      setErr(readError(e).msg);
      return;
    }
    const hitIdx = flt ? MODS.findIndex((m) => modHit(m, flt)) : -1;
    const first = emps[0];
    const a =
      emps.length === 0
        ? `I could not find an employee for "${text}". Try the employee ID, full or part of the name, file number or the last 4 digits of the NID.`
        : emps.length === 1 && first
          ? `Found ${first.name_en} (${first.employee_no}). ${hitIdx >= 0 ? `Opened point ${hitIdx + 1}. ${MODS[hitIdx]?.t ?? ""}.` : "Choose a point below."}`
          : `${emps.length} employees match. Pick one below.`;
    setLog((l) => [...l, { q: text, a }].slice(-4));
    setCands(emps.length > 1 ? emps : []);
    if (emps.length === 1 && first) await open(first.id, hitIdx >= 0 ? hitIdx + 1 : null);
    else {
      setSel(null);
      setRec(null);
      setSecs(null);
    }
  }

  const total = useMemo(() => (secs ?? []).reduce((a, s) => a + s.count, 0), [secs]);
  const who = rec ? `${rec.name?.name_en ?? ""} (${rec.employee_no})` : "";
  const chips = (people?.items ?? []).slice(0, 3).map((p, i) => (i === 2 ? `${p.employee_no} transfer` : i === 0 ? p.employee_no : p.name_en));

  let main: ReactNode = null;
  if (rec && secs) {
    const cnt = (ids: string[]) => secs.filter((s) => ids.includes(s.m.id)).reduce((a, s) => a + s.count, 0);
    main = (
      <>
        <div className="card">
          <div className="head">
            <div>
              <h2>
                {rec.name?.name_en}{" "}
                <span className="muted" style={{ fontSize: 14 }}>
                  {rec.name?.name_bn}
                </span>
              </h2>
              <p>
                {rec.employee_no} · {rec.posting?.designation_short_name ?? ""} · {rec.posting?.post_name_en ?? ""} · {rec.posting?.office_name_en ?? ""}
              </p>
            </div>
            <div className="acts">
              {rec.status ? <Pill v={rec.status.name_en} /> : null}
              <button className="btn" onClick={() => setDoc({ title: "Full record", cat: "Statement", blocks: secs.flatMap((s) => s.blocks) })}>
                Full record document
              </button>
              <button className="btn" onClick={() => setPds(rec.id)}>
                Personal Data Sheet
              </button>
            </div>
          </div>
        </div>
        {pt === null ? (
          <div className="card">
            <div className="head">
              <div>
                <h3>{secs.length} points</h3>
                <p>{total} records. Choose a group, then click a point to open it.</p>
              </div>
              <div className="acts">
                <button className="btn" onClick={() => setPt("all")}>
                  Show everything on one page
                </button>
              </div>
            </div>
            <div className="sp8" />
            <div className="tabs">
              {GROUPS.map((g) => (
                <button key={g.id} className={`tab ${grp === g.id ? "on" : ""}`} onClick={() => setGrp(g.id)}>
                  {g.t} <span className="muted">{cnt(g.m)}</span>
                </button>
              ))}
              <button className={`tab ${grp === "all" ? "on" : ""}`} onClick={() => setGrp("all")}>
                All groups
              </button>
            </div>
            {GROUPS.filter((g) => grp === "all" || g.id === grp).map((g) => (
              <div key={g.id}>
                <div className="sp8" />
                <h4 style={{ margin: "6px 0" }}>
                  {g.t}{" "}
                  <span className="muted" style={{ fontWeight: 400 }}>
                    {g.bn}
                  </span>
                </h4>
                <div className="idx2">
                  {secs
                    .filter((s) => g.m.includes(s.m.id))
                    .map((s) => (
                      <button key={s.no} className={`pt ${s.count ? "" : "z"}`} onClick={() => setPt(s.no)}>
                        <span className="ph">
                          <b>
                            {s.no}. {s.m.t}
                          </b>
                          <span className={`pill ${s.count ? "o" : ""}`}>{s.ok ? s.count : "🔒"}</span>
                        </span>
                        {s.blocks.length ? (
                          s.blocks.map((b, i) => (
                            <span className="sb" key={b.t}>
                              {s.no}.{i + 1} {b.t} <em>{b.kv ? "" : b.rows.length}</em>
                            </span>
                          ))
                        ) : (
                          <span className="sb">{s.pending ? "Connected in a later step" : "No records"}</span>
                        )}
                      </button>
                    ))}
                </div>
              </div>
            ))}
          </div>
        ) : (
          <>
            <div className="acts">
              <button className="btn" onClick={() => setPt(null)}>
                ← All {secs.length} points
              </button>
            </div>
            {secs
              .filter((s) => pt === "all" || s.no === pt)
              .map((s) => (
                <SectionCard key={s.no} sc={s} onDoc={(title, cat, blocks) => setDoc({ title, cat, blocks })} />
              ))}
          </>
        )}
      </>
    );
  } else if (sel) main = <p className="muted">{err || "Loading…"}</p>;

  return (
    <div className="ask">
      <aside className="card people">
        <div className="head">
          <h3>People</h3>
          <span className="chip">{people?.total ?? 0}</span>
        </div>
        <input placeholder="Filter people" value={pf} onChange={(e) => setPf(e.target.value)} aria-label="Filter people" style={{ width: "100%", margin: "10px 0 6px" }} />
        <div className="pl">
          {people?.items.length ? (
            people.items.map((p) => (
              <button key={p.id} className={`ppl ${sel === p.id ? "on" : ""}`} onClick={() => open(p.id)}>
                <span className="pav" style={{ background: avCol(p.name_en) }}>
                  {initials(p.name_en)}
                </span>
                <span className="pt2">
                  <b>{p.name_en}</b>
                  <small>
                    {p.employee_no} · {p.designation_short_name ?? ""}
                  </small>
                </span>
              </button>
            ))
          ) : (
            <p className="muted" style={{ padding: 8 }}>
              No one matches.
            </p>
          )}
        </div>
      </aside>
      <div className="askc">
        <Head t="Employee 360" sub='Ask by name, employee ID, file number or NID last 4. Add a word to open one point, for example the employee ID followed by "transfer".' />
        <div className="card" style={{ marginTop: 12 }}>
          <form
            className="cmdf q"
            onSubmit={(e: FormEvent) => {
              e.preventDefault();
              void ask(cmd);
            }}
          >
            <input className="big" placeholder="Employee ID, name, file number or NID last 4 (add a word such as transfer)" value={cmd} onChange={(e) => setCmd(e.target.value)} aria-label="Employee lookup" />
            <button className="btn pri">Ask</button>
          </form>
          {chips.length ? (
            <div className="row" style={{ marginTop: 8 }}>
              <span className="chip">Try:</span>
              {chips.map((q) => (
                <button
                  key={q}
                  className="btn sm"
                  onClick={() => {
                    setCmd(q);
                    void ask(q);
                  }}
                >
                  {q}
                </button>
              ))}
            </div>
          ) : null}
          {log.map((l, i) => (
            <div key={i}>
              <div className="bub u">{l.q}</div>
              <div className="bub a">{l.a}</div>
            </div>
          ))}
          {err && !sel ? <p style={{ color: "var(--bad)" }}>{err}</p> : null}
        </div>
        {!sel && cands.length > 1 ? (
          <div className="card">
            <div className="tw">
              <table>
                <thead>
                  <tr>
                    <th>ID</th>
                    <th>Name</th>
                    <th>Designation</th>
                    <th>Place of posting</th>
                    <th />
                  </tr>
                </thead>
                <tbody>
                  {cands.map((p) => (
                    <tr key={p.id}>
                      <td>{p.employee_no}</td>
                      <td>{p.name_en}</td>
                      <td>{p.designation_short_name}</td>
                      <td>{p.office_name_en}</td>
                      <td>
                        <button className="btn sm pri" onClick={() => open(p.id)}>
                          Open
                        </button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </div>
        ) : null}
        {main}
      </div>
      <aside className="askr">
        <SideRight />
      </aside>
      {doc ? <DocPaper title={doc.title} cat={doc.cat} who={who} blocks={doc.blocks} onClose={() => setDoc(null)} /> : null}
      {pds ? <PdsSheet employeeId={pds} onClose={() => setPds(null)} /> : null}
    </div>
  );
}

