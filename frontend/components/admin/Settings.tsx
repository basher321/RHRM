"use client";

// GAP-06 (spec 906): the administration screens that were still missing - menu builder,
// field rules per role, field help texts and pay scales. They use the existing APIs of
// spec 32; changes may go to a checker for approval (maker-checker), as everywhere else.

import Link from "next/link";
import { useCallback, useEffect, useMemo, useState } from "react";
import { api, type Page } from "@/lib/api";
import { pageHref } from "@/lib/company";
import { readError } from "@/lib/errors";
import { loadFieldHelp, type HelpRow } from "@/lib/fieldHelp";
import { fmtD, moneyPoisha, todayIso } from "@/lib/format";
import { REGISTERS } from "@/lib/registers";
import { SETUP_LINKS } from "@/lib/registers/setup";
import { useSession } from "@/lib/session";
import { EMPLOYEE_FORM_FIELDS } from "../employee/EmployeeForm";
import { Drawer, Fld, Grid, Sec } from "../Form";
import { Head, Pill } from "../Screen";

const sentNote = (r: unknown, done = "Saved.") =>
  r && typeof r === "object" && "approval_request_id" in r ? "Sent for approval. It applies when a checker approves it." : done;
const cap = (s: string) => s.replace(/_/g, " ").replace(/^./, (c) => c.toUpperCase());
const toPoisha = (tk: string) => Math.round(Number(tk) * 100);

function SetupLinks({ self }: { self: string }) {
  return (
    <>
      {SETUP_LINKS.filter((l) => l.key !== self).map((l) => (
        <Link key={l.key} className="btn" href={pageHref("crud:" + l.key)}>
          {l.label}
        </Link>
      ))}
    </>
  );
}

function Msg({ m }: { m: string }) {
  return m ? <p className="muted" style={{ marginTop: 8 }}>{m}</p> : null;
}

// ---------------------------------------------------------------------------------------
// Resources (permission areas), read from the first role's permission list.

interface Resource {
  resource_id: string;
  resource_code: string;
  resource_name_en: string;
}

function useResources(enabled: boolean): Resource[] {
  const [rows, setRows] = useState<Resource[]>([]);
  useEffect(() => {
    if (!enabled) return;
    let live = true;
    api<Page<{ id: string }>>("/api/v1/admin/roles", { query: { page_size: 1 } })
      .then(async (p) => {
        const first = p.items[0];
        if (!first) return [];
        return (await api<{ items: Resource[] }>(`/api/v1/admin/roles/${first.id}/permissions`)).items;
      })
      .then((r) => live && setRows([...r].sort((a, b) => a.resource_code.localeCompare(b.resource_code))))
      .catch(() => live && setRows([]));
    return () => {
      live = false;
    };
  }, [enabled]);
  return rows;
}

// ---------------------------------------------------------------------------------------
// Menu builder (Annex-I "User definable menu creation", "Menu option").

interface MenuNode {
  id: string;
  menu_code: string;
  parent_id: string | null;
  parent_code: string | null;
  label_en: string;
  label_bn: string | null;
  route: string | null;
  resource_id: string | null;
  resource_code: string | null;
  sort_order: number;
  is_active: boolean;
  version: string;
  children: MenuNode[];
}

function flatten(nodes: MenuNode[], depth = 0): [MenuNode, number][] {
  return nodes.flatMap((n) => [[n, depth] as [MenuNode, number], ...flatten(n.children, depth + 1)]);
}

function MenuDrawer({
  node,
  all,
  resources,
  onClose,
  onSaved,
}: {
  node: MenuNode | null;
  all: MenuNode[];
  resources: Resource[];
  onClose: () => void;
  onSaved: (m: string) => void;
}) {
  const [v, setV] = useState({
    menu_code: node?.menu_code ?? "",
    parent_id: node?.parent_id ?? "",
    label_en: node?.label_en ?? "",
    label_bn: node?.label_bn ?? "",
    route: node?.route ?? "",
    resource_id: node?.resource_id ?? "",
    sort_order: String(node?.sort_order ?? 100),
    is_active: node ? String(node.is_active) : "true",
  });
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);
  const set = (k: keyof typeof v) => (e: { target: { value: string } }) => setV((s) => ({ ...s, [k]: e.target.value }));
  const nul = (s: string) => (s.trim() === "" ? null : s.trim());

  async function save() {
    if (!v.label_en.trim() || (!node && !v.menu_code.trim())) {
      setMsg("Please fill the required fields.");
      return;
    }
    setSaving(true);
    setMsg("");
    const body: Record<string, unknown> = {
      parent_id: nul(v.parent_id),
      label_en: v.label_en.trim(),
      label_bn: nul(v.label_bn),
      route: nul(v.route),
      resource_id: nul(v.resource_id),
      sort_order: Number(v.sort_order || 100),
    };
    try {
      const r = node
        ? await api(`/api/v1/admin/menus/${node.id}`, { method: "PATCH", body: { ...body, is_active: v.is_active === "true", version: node.version } })
        : await api("/api/v1/admin/menus", { method: "POST", body: { ...body, menu_code: v.menu_code.trim() } });
      onSaved(sentNote(r));
    } catch (e) {
      setMsg(readError(e).msg);
    } finally {
      setSaving(false);
    }
  }

  return (
    <Drawer title={node ? `Edit menu item ${node.menu_code}` : "New menu item"} onClose={onClose} onSubmit={save} saving={saving} err={msg}>
      <Grid>
        <Fld label="Code" req htmlFor="m_code" help="Lower case letters, digits, _ and . (cannot be changed later).">
          <input id="m_code" value={v.menu_code} disabled={!!node} onChange={set("menu_code")} />
        </Fld>
        <Fld label="Under (parent item)" htmlFor="m_parent" help="Empty = a top-level group.">
          <select id="m_parent" value={v.parent_id} onChange={set("parent_id")}>
            <option value="">(top level)</option>
            {all
              .filter((m) => m.id !== node?.id)
              .map((m) => (
                <option key={m.id} value={m.id}>
                  {m.label_en} ({m.menu_code})
                </option>
              ))}
          </select>
        </Fld>
        <Fld label="Label" req htmlFor="m_label">
          <input id="m_label" value={v.label_en} onChange={set("label_en")} />
        </Fld>
        <Fld label="Label (Bengali)" htmlFor="m_label_bn">
          <input id="m_label_bn" value={v.label_bn} onChange={set("label_bn")} />
        </Fld>
        <Fld label="Screen address" htmlFor="m_route" help="e.g. /crud/pf.ledger or /reports. Empty for a group.">
          <input id="m_route" value={v.route} onChange={set("route")} />
        </Fld>
        <Fld label="Shown to users who can view" htmlFor="m_res" help="Empty = every signed-in user.">
          <select id="m_res" value={v.resource_id} onChange={set("resource_id")}>
            <option value="">(everyone)</option>
            {resources.map((r) => (
              <option key={r.resource_id} value={r.resource_id}>
                {r.resource_name_en} ({r.resource_code})
              </option>
            ))}
          </select>
        </Fld>
        <Fld label="Order" htmlFor="m_sort">
          <input id="m_sort" type="number" value={v.sort_order} onChange={set("sort_order")} />
        </Fld>
        {node ? (
          <Fld label="Active" htmlFor="m_act">
            <select id="m_act" value={v.is_active} onChange={set("is_active")}>
              <option value="true">Yes</option>
              <option value="false">No (hidden from the menu)</option>
            </select>
          </Fld>
        ) : null}
      </Grid>
    </Drawer>
  );
}

export function MenuBuilderPage() {
  const { can } = useSession();
  const [tree, setTree] = useState<MenuNode[]>([]);
  const [msg, setMsg] = useState("");
  const [open, setOpen] = useState<MenuNode | "new" | null>(null);
  const [tick, setTick] = useState(0);
  const resources = useResources(can("users_roles", "view"));
  useEffect(() => {
    api<MenuNode[]>("/api/v1/admin/menus")
      .then(setTree)
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [tick]);
  const rows = useMemo(() => flatten(tree), [tree]);
  const edit = can("masters", "edit");
  return (
    <>
      <Head
        t="Menu Builder"
        sub="Menu items and groups of the bank's own menu. An item is shown only to users who can view its module. Items are hidden (inactive), never deleted."
        acts={
          <>
            <SetupLinks self="set.menus" />
            {edit ? (
              <button className="btn pri" onClick={() => setOpen("new")}>
                + New item
              </button>
            ) : null}
          </>
        }
      />
      <div className="card" style={{ marginTop: 12 }}>
        <Msg m={msg} />
        <div className="tw">
          <table>
            <thead>
              <tr>
                <th>Label</th>
                <th>Code</th>
                <th>Screen address</th>
                <th>Module</th>
                <th>Order</th>
                <th>Status</th>
                <th />
              </tr>
            </thead>
            <tbody>
              {rows.map(([n, d]) => (
                <tr key={n.id}>
                  <td style={{ paddingLeft: 8 + d * 22 }}>
                    {d ? "└ " : ""}
                    <b>{n.label_en}</b>
                    {n.label_bn ? <span className="muted"> · {n.label_bn}</span> : null}
                  </td>
                  <td>{n.menu_code}</td>
                  <td>{n.route ?? ""}</td>
                  <td>{n.resource_code ?? "Everyone"}</td>
                  <td>{n.sort_order}</td>
                  <td>
                    <Pill v={n.is_active ? "Active" : "Inactive"} />
                  </td>
                  <td>
                    {edit ? (
                      <button className="btn sm" onClick={() => setOpen(n)}>
                        Edit
                      </button>
                    ) : null}
                  </td>
                </tr>
              ))}
              {rows.length === 0 ? (
                <tr>
                  <td colSpan={7} className="muted">
                    No menu items yet.
                  </td>
                </tr>
              ) : null}
            </tbody>
          </table>
        </div>
      </div>
      {open ? (
        <MenuDrawer
          node={open === "new" ? null : open}
          all={rows.map(([n]) => n)}
          resources={resources}
          onClose={() => setOpen(null)}
          onSaved={(m) => {
            setOpen(null);
            setMsg(m);
            setTick((t) => t + 1);
          }}
        />
      ) : null}
    </>
  );
}

// ---------------------------------------------------------------------------------------
// Field rules per role (Annex-I "field level security", "Screen level", R0026).

interface Role {
  id: string;
  role_code: string;
  name_en: string;
}
interface FieldRule {
  id: string;
  resource_code: string;
  field_name: string;
  access: "hidden" | "read" | "edit";
  is_required: boolean;
  version: string;
}

/** Employee record fields that field rules apply to (backend services/employees.py CORE_FIELDS
 * and the encrypted NID / E-TIN). */
const EMPLOYEE_FIELDS = [
  "employee_no", "personal_file_no", "file_post_code", "date_of_birth", "dob_source", "dob_as_per_nid",
  "gender", "religion_id", "blood_group", "marital_status", "marriage_date", "home_district_id",
  "nationality", "nid_last4", "etin_last4", "nid_enc", "etin_enc", "email", "mobile", "emergency_mobile",
  "languages", "joining_date", "appointed_office_id", "confirmation_date", "prl_start_date",
  "retirement_date", "photo_document_id", "signature_document_id",
];
const ACCESS: [FieldRule["access"], string][] = [
  ["hidden", "Hidden"],
  ["read", "Read only"],
  ["edit", "Can edit"],
];

export function FieldRulesPage() {
  const { can } = useSession();
  const [roles, setRoles] = useState<Role[]>([]);
  const [role, setRole] = useState("");
  const [rules, setRules] = useState<FieldRule[]>([]);
  const [msg, setMsg] = useState("");
  const [tick, setTick] = useState(0);
  const [add, setAdd] = useState({ field_name: "", access: "read", is_required: "false" });
  const [busy, setBusy] = useState(false);
  const edit = can("users_roles", "edit");

  useEffect(() => {
    api<Page<Role>>("/api/v1/admin/roles", { query: { page_size: 200, sort: "code" } })
      .then((p) => {
        setRoles(p.items);
        setRole((r) => r || (p.items[0]?.id ?? ""));
      })
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, []);
  useEffect(() => {
    if (!role) return;
    api<Page<FieldRule>>(`/api/v1/admin/roles/${role}/field-rules`, { query: { page_size: 200 } })
      .then((p) => setRules(p.items))
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [role, tick]);

  async function run(fn: () => Promise<unknown>) {
    setBusy(true);
    setMsg("");
    try {
      setMsg(sentNote(await fn()));
      setTick((t) => t + 1);
    } catch (e) {
      setMsg(readError(e).msg);
    } finally {
      setBusy(false);
    }
  }
  const change = (r: FieldRule, body: Record<string, unknown>) =>
    run(() => api(`/api/v1/admin/roles/${role}/field-rules/${r.id}`, { method: "PATCH", body: { ...body, version: r.version } }));
  const used = new Set(rules.map((r) => r.field_name));

  return (
    <>
      <Head
        t="Field Rules"
        sub="Which fields of the Employee Register each role may see or change, and which are required. A role without a rule for a field can edit it; when a user has several roles the most open rule wins."
        acts={<SetupLinks self="set.fieldrules" />}
      />
      <div className="card" style={{ marginTop: 12 }}>
        <Grid>
          <Fld label="Role" htmlFor="fr_role">
            <select id="fr_role" value={role} onChange={(e) => setRole(e.target.value)}>
              {roles.map((r) => (
                <option key={r.id} value={r.id}>
                  {r.name_en} ({r.role_code})
                </option>
              ))}
            </select>
          </Fld>
        </Grid>
        <Msg m={msg} />
        <div className="tw" style={{ marginTop: 8 }}>
          <table>
            <thead>
              <tr>
                <th>Module</th>
                <th>Field</th>
                <th>Access</th>
                <th>Required</th>
              </tr>
            </thead>
            <tbody>
              {rules.map((r) => (
                <tr key={r.id}>
                  <td>{r.resource_code}</td>
                  <td>{cap(r.field_name)}</td>
                  <td>
                    <select
                      aria-label={`Access to ${r.field_name}`}
                      value={r.access}
                      disabled={!edit || busy}
                      onChange={(e) => change(r, { access: e.target.value })}
                    >
                      {ACCESS.map(([k, t]) => (
                        <option key={k} value={k}>
                          {t}
                        </option>
                      ))}
                    </select>
                  </td>
                  <td>
                    <input
                      type="checkbox"
                      aria-label={`${r.field_name} required`}
                      checked={r.is_required}
                      disabled={!edit || busy}
                      onChange={(e) => change(r, { is_required: e.target.checked })}
                    />
                  </td>
                </tr>
              ))}
              {rules.length === 0 ? (
                <tr>
                  <td colSpan={4} className="muted">
                    No rules: this role can edit every field it can reach.
                  </td>
                </tr>
              ) : null}
            </tbody>
          </table>
        </div>
        {edit && role ? (
          <>
            <Sec t="Add a rule" />
            <Grid>
              <Fld label="Field" req htmlFor="fr_field">
                <select id="fr_field" value={add.field_name} onChange={(e) => setAdd((s) => ({ ...s, field_name: e.target.value }))}>
                  <option value="">Select…</option>
                  {EMPLOYEE_FIELDS.filter((f) => !used.has(f)).map((f) => (
                    <option key={f} value={f}>
                      {cap(f)}
                    </option>
                  ))}
                </select>
              </Fld>
              <Fld label="Access" htmlFor="fr_access">
                <select id="fr_access" value={add.access} onChange={(e) => setAdd((s) => ({ ...s, access: e.target.value }))}>
                  {ACCESS.map(([k, t]) => (
                    <option key={k} value={k}>
                      {t}
                    </option>
                  ))}
                </select>
              </Fld>
              <Fld label="Required" htmlFor="fr_req">
                <select id="fr_req" value={add.is_required} onChange={(e) => setAdd((s) => ({ ...s, is_required: e.target.value }))}>
                  <option value="false">No</option>
                  <option value="true">Yes</option>
                </select>
              </Fld>
            </Grid>
            <div className="acts" style={{ justifyContent: "flex-end", marginTop: 8 }}>
              <button
                className="btn pri"
                disabled={busy || !add.field_name}
                onClick={() =>
                  run(async () => {
                    const r = await api(`/api/v1/admin/roles/${role}/field-rules`, {
                      method: "POST",
                      body: { resource_code: "employee_records", field_name: add.field_name, access: add.access, is_required: add.is_required === "true" },
                    });
                    setAdd({ field_name: "", access: "read", is_required: "false" });
                    return r;
                  })
                }
              >
                Add rule
              </button>
            </div>
          </>
        ) : null}
      </div>
    </>
  );
}

// ---------------------------------------------------------------------------------------
// Field help (Annex-I "Help message for every field", "context-sensitive help").

export function FieldHelpPage() {
  const { can } = useSession();
  const screens = useMemo(
    () =>
      [{ key: "emp.emp", title: "Employee Register" }, ...Object.values(REGISTERS).map((d) => ({ key: d.key, title: d.title }))]
        .sort((a, b) => a.title.localeCompare(b.title)),
    [],
  );
  const [screen, setScreen] = useState(screens[0]?.key ?? "");
  const [saved, setSaved] = useState<Record<string, HelpRow>>({});
  const [text, setText] = useState<Record<string, string>>({});
  const [msg, setMsg] = useState("");
  const [busy, setBusy] = useState(false);
  const edit = can("masters", "edit");
  const def = REGISTERS[screen];
  const fields = useMemo(() => {
    const out = new Map<string, { k: string; t: string; code?: string }>();
    for (const f of def?.fields ?? (screen === "emp.emp" ? EMPLOYEE_FORM_FIELDS() : [])) out.set(f.k, { k: f.k, t: f.t, code: f.help });
    for (const a of def?.actions ?? []) for (const f of a.ask ?? []) if (!out.has(f.k)) out.set(f.k, { k: f.k, t: `${f.t} (${a.label})`, code: f.help });
    return [...out.values()];
  }, [def, screen]);

  const load = useCallback(
    (fresh: boolean) => {
      if (!screen) return;
      loadFieldHelp(screen, fresh).then((rows) => {
        const m = Object.fromEntries(rows.map((r) => [r.field_name, r]));
        setSaved(m);
        setText(Object.fromEntries(rows.map((r) => [r.field_name, r.help_en])));
      });
    },
    [screen],
  );
  useEffect(() => load(false), [load]);

  const changed = fields.filter((f) => (text[f.k] ?? "").trim() && (text[f.k] ?? "").trim() !== (saved[f.k]?.help_en ?? ""));
  async function save() {
    setBusy(true);
    setMsg("");
    try {
      const r = await api("/api/v1/admin/field-help", {
        method: "PUT",
        body: { items: changed.map((f) => ({ screen_code: screen, field_name: f.k, help_en: (text[f.k] ?? "").trim(), help_bn: saved[f.k]?.help_bn ?? null })) },
      });
      setMsg(sentNote(r));
      load(true);
    } catch (e) {
      setMsg(readError(e).msg);
    } finally {
      setBusy(false);
    }
  }

  return (
    <>
      <Head
        t="Field Help"
        sub="The help line shown under each field of a screen. It replaces the built-in hint. Clearing a text is not possible (help is kept); write a new text instead."
        acts={
          <>
            <SetupLinks self="set.help" />
            {edit ? (
              <button className="btn pri" disabled={busy || changed.length === 0} onClick={save}>
                Save {changed.length ? `(${changed.length})` : ""}
              </button>
            ) : null}
          </>
        }
      />
      <div className="card" style={{ marginTop: 12 }}>
        <Grid>
          <Fld label="Screen" htmlFor="fh_screen">
            <select id="fh_screen" value={screen} onChange={(e) => setScreen(e.target.value)}>
              {screens.map((s) => (
                <option key={s.key} value={s.key}>
                  {s.title} ({s.key})
                </option>
              ))}
            </select>
          </Fld>
        </Grid>
        <Msg m={msg} />
        <div className="tw" style={{ marginTop: 8 }}>
          <table>
            <thead>
              <tr>
                <th>Field</th>
                <th>Built-in hint</th>
                <th>Help text</th>
              </tr>
            </thead>
            <tbody>
              {fields.map((f) => (
                <tr key={f.k}>
                  <td>
                    <b>{f.t}</b>
                    <br />
                    <span className="muted">{f.k}</span>
                  </td>
                  <td className="muted">{f.code ?? ""}</td>
                  <td style={{ minWidth: 280 }}>
                    <input
                      aria-label={`Help for ${f.t}`}
                      style={{ width: "100%" }}
                      maxLength={4000}
                      value={text[f.k] ?? ""}
                      disabled={!edit}
                      onChange={(e) => setText((s) => ({ ...s, [f.k]: e.target.value }))}
                    />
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

// ---------------------------------------------------------------------------------------
// Pay scales (national pay scale, grades and steps used by pay fixation and payroll).

interface Scale {
  id: string;
  scale_code: string;
  name_en: string;
  effective_from: string;
  effective_to: string | null;
  annual_increment_bps: number;
  step_rounding_poisha: number;
  is_current: boolean;
  is_active: boolean;
}
interface Grade {
  id: string;
  grade_no: number;
  start_basic_poisha: number;
  max_basic_poisha: number;
  steps: { step_no: number; basic_poisha: number }[];
}

function ScaleView({ scale, onClose }: { scale: Scale; onClose: () => void }) {
  const { can } = useSession();
  const [grades, setGrades] = useState<Grade[]>([]);
  const [msg, setMsg] = useState("");
  const [tick, setTick] = useState(0);
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    api<{ grades: Grade[] }>(`/api/v1/pay-scales/${scale.id}/grades`)
      .then((r) => setGrades(r.grades))
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [scale.id, tick]);
  async function gen(g: Grade) {
    setBusy(true);
    setMsg("");
    try {
      setMsg(sentNote(await api(`/api/v1/pay-grades/${g.id}/generate-steps`, { method: "POST" }), `Steps of grade ${g.grade_no} generated.`));
      setTick((t) => t + 1);
    } catch (e) {
      setMsg(readError(e).msg);
    } finally {
      setBusy(false);
    }
  }
  return (
    <Drawer title={`${scale.name_en} (${scale.scale_code})`} onClose={onClose} wide>
      <p className="muted">
        From {fmtD(scale.effective_from)}
        {scale.effective_to ? ` to ${fmtD(scale.effective_to)}` : ""} · annual increment {scale.annual_increment_bps / 100}% · steps rounded to{" "}
        {moneyPoisha(scale.step_rounding_poisha)}
      </p>
      <Msg m={msg} />
      <div className="tw">
        <table>
          <thead>
            <tr>
              <th>Grade</th>
              <th>Start basic</th>
              <th>Maximum basic</th>
              <th>Steps</th>
              <th />
            </tr>
          </thead>
          <tbody>
            {grades.map((g) => (
              <tr key={g.id}>
                <td>{g.grade_no}</td>
                <td>{moneyPoisha(g.start_basic_poisha)}</td>
                <td>{moneyPoisha(g.max_basic_poisha)}</td>
                <td style={{ maxWidth: 420 }}>{g.steps.length ? g.steps.map((s) => moneyPoisha(s.basic_poisha)).join(" · ") : <span className="muted">none</span>}</td>
                <td>
                  {can("masters", "edit") ? (
                    <button className="btn sm" disabled={busy} onClick={() => gen(g)}>
                      Generate steps
                    </button>
                  ) : null}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </Drawer>
  );
}

interface GradeIn {
  grade_no: string;
  start: string;
  max: string;
}

function NewScale({ onClose, onSaved }: { onClose: () => void; onSaved: (m: string) => void }) {
  const [v, setV] = useState({ scale_code: "", name_en: "", effective_from: todayIso(), effective_to: "", increment: "5", rounding: "10", is_current: "false" });
  const [grades, setGrades] = useState<GradeIn[]>(Array.from({ length: 20 }, (_, i) => ({ grade_no: String(i + 1), start: "", max: "" })));
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);
  const set = (k: keyof typeof v) => (e: { target: { value: string } }) => setV((s) => ({ ...s, [k]: e.target.value }));
  const setG = (i: number, k: keyof GradeIn, val: string) => setGrades((gs) => gs.map((g, j) => (j === i ? { ...g, [k]: val } : g)));

  async function save() {
    const filled = grades.filter((g) => g.start.trim() && g.max.trim());
    if (!v.scale_code.trim() || !v.name_en.trim() || !v.effective_from || filled.length === 0) {
      setMsg("Please fill the code, name, effective date and at least one grade.");
      return;
    }
    setSaving(true);
    setMsg("");
    try {
      const r = await api("/api/v1/pay-scales", {
        method: "POST",
        body: {
          scale_code: v.scale_code.trim(),
          name_en: v.name_en.trim(),
          effective_from: v.effective_from,
          effective_to: v.effective_to || null,
          annual_increment_bps: Math.round(Number(v.increment) * 100),
          step_rounding_poisha: toPoisha(v.rounding),
          is_current: v.is_current === "true",
          grades: filled.map((g) => ({ grade_no: Number(g.grade_no), start_basic_poisha: toPoisha(g.start), max_basic_poisha: toPoisha(g.max) })),
        },
      });
      onSaved(sentNote(r, "Pay scale created. Generate the steps of each grade from its view."));
    } catch (e) {
      setMsg(readError(e).msg);
    } finally {
      setSaving(false);
    }
  }

  return (
    <Drawer title="New pay scale" onClose={onClose} onSubmit={save} saving={saving} err={msg} wide>
      <Grid>
        <Fld label="Code" req htmlFor="ps_code" help="e.g. nps_2015">
          <input id="ps_code" value={v.scale_code} onChange={set("scale_code")} />
        </Fld>
        <Fld label="Name" req htmlFor="ps_name">
          <input id="ps_name" value={v.name_en} onChange={set("name_en")} />
        </Fld>
        <Fld label="Effective from" req htmlFor="ps_from">
          <input id="ps_from" type="date" value={v.effective_from} onChange={set("effective_from")} />
        </Fld>
        <Fld label="Effective to" htmlFor="ps_to">
          <input id="ps_to" type="date" value={v.effective_to} onChange={set("effective_to")} />
        </Fld>
        <Fld label="Annual increment (%)" req htmlFor="ps_inc">
          <input id="ps_inc" type="number" step="0.01" value={v.increment} onChange={set("increment")} />
        </Fld>
        <Fld label="Round steps to (Tk)" req htmlFor="ps_round">
          <input id="ps_round" type="number" step="0.01" value={v.rounding} onChange={set("rounding")} />
        </Fld>
        <Fld label="Current scale" htmlFor="ps_cur">
          <select id="ps_cur" value={v.is_current} onChange={set("is_current")}>
            <option value="false">No</option>
            <option value="true">Yes</option>
          </select>
        </Fld>
      </Grid>
      <Sec t="Grades (leave a grade empty to skip it)" />
      <div className="tw">
        <table>
          <thead>
            <tr>
              <th>Grade</th>
              <th>Start basic (Tk)</th>
              <th>Maximum basic (Tk)</th>
            </tr>
          </thead>
          <tbody>
            {grades.map((g, i) => (
              <tr key={g.grade_no}>
                <td>{g.grade_no}</td>
                <td>
                  <input type="number" step="0.01" aria-label={`Grade ${g.grade_no} start basic`} value={g.start} onChange={(e) => setG(i, "start", e.target.value)} />
                </td>
                <td>
                  <input type="number" step="0.01" aria-label={`Grade ${g.grade_no} maximum basic`} value={g.max} onChange={(e) => setG(i, "max", e.target.value)} />
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </Drawer>
  );
}

export function PayScalesPage() {
  const { can } = useSession();
  const [rows, setRows] = useState<Scale[]>([]);
  const [msg, setMsg] = useState("");
  const [open, setOpen] = useState<Scale | "new" | null>(null);
  const [tick, setTick] = useState(0);
  useEffect(() => {
    api<Page<Scale>>("/api/v1/pay-scales", { query: { page_size: 100 } })
      .then((p) => setRows(p.items))
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [tick]);
  return (
    <>
      <Head
        t="Pay Scales"
        sub="National pay scales with their grades and steps, used by pay fixation and payroll."
        acts={
          <>
            <SetupLinks self="set.payscales" />
            {can("masters", "create") && can("masters", "edit") ? (
              <button className="btn pri" onClick={() => setOpen("new")}>
                + New pay scale
              </button>
            ) : null}
          </>
        }
      />
      <div className="card" style={{ marginTop: 12 }}>
        <Msg m={msg} />
        <div className="tw">
          <table>
            <thead>
              <tr>
                <th>Code</th>
                <th>Pay scale</th>
                <th>From</th>
                <th>To</th>
                <th>Increment</th>
                <th>Status</th>
                <th />
              </tr>
            </thead>
            <tbody>
              {rows.map((s) => (
                <tr key={s.id}>
                  <td>{s.scale_code}</td>
                  <td>{s.name_en}</td>
                  <td>{fmtD(s.effective_from)}</td>
                  <td>{s.effective_to ? fmtD(s.effective_to) : ""}</td>
                  <td>{s.annual_increment_bps / 100}%</td>
                  <td>
                    <Pill v={s.is_current ? "Current" : s.is_active ? "Active" : "Inactive"} />
                  </td>
                  <td>
                    <button className="btn sm" onClick={() => setOpen(s)}>
                      View
                    </button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
      {open === "new" ? (
        <NewScale
          onClose={() => setOpen(null)}
          onSaved={(m) => {
            setOpen(null);
            setMsg(m);
            setTick((t) => t + 1);
          }}
        />
      ) : open ? (
        <ScaleView scale={open} onClose={() => setOpen(null)} />
      ) : null}
    </>
  );
}

/** Setup pages that are not register lists, by crud key. */
export const SETUP_PAGES: Record<string, () => React.JSX.Element> = {
  "set.menus": MenuBuilderPage,
  "set.fieldrules": FieldRulesPage,
  "set.help": FieldHelpPage,
  "set.payscales": PayScalesPage,
};
