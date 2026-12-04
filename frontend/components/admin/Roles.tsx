"use client";

// Security and Roles (roles() in the design): the permission grid (resource x role,
// one toggle per action), "+ Add role", and a Users tab for accounts, role assignments,
// password reset, unlock and disable. Changes may need a checker's approval (spec 32 F):
// the API then answers 202 and the change waits in Approvals.

import { useCallback, useEffect, useState } from "react";
import { api, type Page } from "@/lib/api";
import { readError } from "@/lib/errors";
import { fmtTs } from "@/lib/format";
import { useSession } from "@/lib/session";
import { Drawer, EmployeePick, Fld, Grid, LookupSelect } from "../Form";
import { Head, Pill } from "../Screen";

interface Role {
  id: string;
  role_code: string;
  name_en: string;
  is_system: boolean;
  is_active: boolean;
  version: string;
}
interface Perm {
  resource_id: string;
  resource_code: string;
  resource_name_en: string;
  module_code: string | null;
  can_view: boolean;
  can_create: boolean;
  can_edit: boolean;
  can_approve: boolean;
  can_export: boolean;
}
type Flag = "can_view" | "can_create" | "can_edit" | "can_approve" | "can_export";
const FLAGS: [Flag, string, string][] = [
  ["can_view", "V", "View"],
  ["can_create", "C", "Create"],
  ["can_edit", "E", "Edit"],
  ["can_approve", "A", "Approve"],
  ["can_export", "X", "Export"],
];

const pendingNote = (r: unknown) =>
  r && typeof r === "object" && "approval_request_id" in r ? "Sent for approval. It applies when a checker approves it." : "";

function PermissionGrid({ roles, onMsg }: { roles: Role[]; onMsg: (m: string) => void }) {
  const { can } = useSession();
  const [grid, setGrid] = useState<Record<string, Perm[]>>({});
  const [dirty, setDirty] = useState<Set<string>>(new Set());
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    let alive = true;
    Promise.all(roles.map(async (r) => [r.id, (await api<{ items: Perm[] }>(`/api/v1/admin/roles/${r.id}/permissions`)).items] as const))
      .then((all) => alive && setGrid(Object.fromEntries(all)))
      .catch((e: unknown) => alive && onMsg(readError(e).msg));
    return () => {
      alive = false;
    };
  }, [roles, onMsg]);

  const first = roles[0] ? grid[roles[0].id] : undefined;
  const resources = first ?? [];
  const toggle = (roleId: string, code: string, f: Flag) => {
    setGrid((g) => ({ ...g, [roleId]: (g[roleId] ?? []).map((p) => (p.resource_code === code ? { ...p, [f]: !p[f] } : p)) }));
    setDirty((d) => new Set(d).add(roleId));
  };

  async function save() {
    setSaving(true);
    const notes: string[] = [];
    try {
      for (const id of dirty) {
        const items = (grid[id] ?? []).map(({ resource_code, can_view, can_create, can_edit, can_approve, can_export }) => ({
          resource_code,
          can_view,
          can_create,
          can_edit,
          can_approve,
          can_export,
        }));
        const r = await api(`/api/v1/admin/roles/${id}/permissions`, { method: "PUT", body: { items } });
        const n = pendingNote(r);
        if (n) notes.push(`${roles.find((x) => x.id === id)?.name_en}: ${n}`);
      }
      setDirty(new Set());
      onMsg(notes.length ? notes.join(" ") : "Permissions saved.");
    } catch (e) {
      onMsg(readError(e).msg);
    } finally {
      setSaving(false);
    }
  }

  return (
    <>
      <p className="muted">
        V view · C create · E edit · A approve (checker) · X export. Records are never deleted, so there is no delete permission.
      </p>
      <div className="tw">
        <table>
          <thead>
            <tr>
              <th>Module</th>
              {roles.map((r) => (
                <th key={r.id}>{r.name_en}</th>
              ))}
            </tr>
          </thead>
          <tbody>
            {resources.map((res) => (
              <tr key={res.resource_code}>
                <td>
                  {res.module_code ? `${res.module_code}. ` : ""}
                  {res.resource_name_en}
                </td>
                {roles.map((r) => {
                  const p = grid[r.id]?.find((x) => x.resource_code === res.resource_code);
                  return (
                    <td key={r.id}>
                      <span className="pm">
                        {FLAGS.map(([f, l, t]) => (
                          <button
                            key={f}
                            className={p?.[f] ? "on" : ""}
                            title={t}
                            disabled={!can("users_roles", "edit")}
                            onClick={() => toggle(r.id, res.resource_code, f)}
                          >
                            {l}
                          </button>
                        ))}
                      </span>
                    </td>
                  );
                })}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <div className="acts" style={{ marginTop: 10, justifyContent: "flex-end" }}>
        <button className="btn pri" disabled={!dirty.size || saving} onClick={save}>
          {saving ? "Saving…" : `Save changes${dirty.size ? ` (${dirty.size} role${dirty.size > 1 ? "s" : ""})` : ""}`}
        </button>
      </div>
    </>
  );
}

interface UserRow {
  id: string;
  username: string;
  display_name: string;
  email: string | null;
  status: string;
  last_login_at: string | null;
  home_office_id: string | null;
  version: string;
}
interface Assignment {
  id: string;
  role_code: string;
  role_name_en: string;
  scope_kind: string;
  scope_office_name_en?: string | null;
  is_current: boolean;
  valid_from: string;
}

const SCOPES: [string, string][] = [
  ["all_offices", "All offices"],
  ["office_tree", "An office and the offices under it"],
  ["own_office", "Own office only"],
  ["own_record", "Own record only (self service)"],
];

function UserDrawer({ user, roles, onClose, onSaved }: { user: UserRow | null; roles: Role[]; onClose: () => void; onSaved: (m: string) => void }) {
  const [v, setV] = useState<Record<string, string>>({
    username: user?.username ?? "",
    display_name: user?.display_name ?? "",
    email: user?.email ?? "",
    home_office_id: user?.home_office_id ?? "",
    employee_id: "",
  });
  // Sign-in method (spec 42 SSO); read from the user's detail, not the list row.
  const [signIn, setSignIn] = useState<{ auth_source: string; sso_subject: string } | null>(null);
  const [auth, setAuth] = useState({ auth_source: "local", sso_subject: "" });
  useEffect(() => {
    if (!user) return;
    api<{ auth_source?: string; sso_subject?: string | null }>(`/api/v1/admin/users/${user.id}`)
      .then((d) => {
        const a = { auth_source: d.auth_source ?? "local", sso_subject: d.sso_subject ?? "" };
        setSignIn(a);
        setAuth(a);
      })
      .catch(() => setSignIn(null));
  }, [user]);
  const [empLabel, setEmpLabel] = useState("");
  const [assign, setAssign] = useState<Assignment[]>([]);
  const [role, setRole] = useState({ role_id: "", scope_kind: "own_office", scope_office_id: "" });
  const [msg, setMsg] = useState("");
  const [saving, setSaving] = useState(false);
  const [temp, setTemp] = useState("");

  const loadRoles = useCallback(() => {
    if (user)
      api<Page<Assignment> | Assignment[]>(`/api/v1/admin/users/${user.id}/roles`, { query: { page_size: 100 } })
        .then((p) => setAssign(Array.isArray(p) ? p : p.items))
        .catch(() => setAssign([]));
  }, [user]);
  useEffect(loadRoles, [loadRoles]);

  async function save() {
    setSaving(true);
    setMsg("");
    try {
      if (user) {
        const body: Record<string, unknown> = { version: user.version };
        if (v.display_name !== user.display_name) body.display_name = v.display_name;
        if ((v.email ?? "") !== (user.email ?? "")) body.email = v.email || null;
        if ((v.home_office_id ?? "") !== (user.home_office_id ?? "")) body.home_office_id = v.home_office_id || null;
        if (v.employee_id) body.employee_id = v.employee_id;
        if (signIn && auth.auth_source !== signIn.auth_source) body.auth_source = auth.auth_source;
        if (signIn && auth.sso_subject.trim() !== signIn.sso_subject) body.sso_subject = auth.sso_subject.trim() || null;
        if (Object.keys(body).length > 1) {
          const r = await api(`/api/v1/admin/users/${user.id}`, { method: "PATCH", body });
          onSaved(pendingNote(r) || "User saved.");
        } else onClose();
      } else {
        const body: Record<string, unknown> = { username: v.username, display_name: v.display_name };
        if (v.email) body.email = v.email;
        if (v.home_office_id) body.home_office_id = v.home_office_id;
        if (v.employee_id) body.employee_id = v.employee_id;
        const r = await api(`/api/v1/admin/users`, { method: "POST", body });
        onSaved(pendingNote(r) || "User created. Open it to give a role, then use Reset password to get the first password.");
      }
    } catch (e) {
      setMsg(readError(e).msg);
    } finally {
      setSaving(false);
    }
  }

  async function addRole() {
    if (!user || !role.role_id) return;
    setMsg("");
    try {
      const body: Record<string, unknown> = { role_id: role.role_id, scope_kind: role.scope_kind };
      if (role.scope_kind === "office_tree" || role.scope_kind === "own_office") body.scope_office_id = role.scope_office_id || null;
      const r = await api(`/api/v1/admin/users/${user.id}/roles`, { method: "POST", body });
      setMsg(pendingNote(r) || "Role given.");
      loadRoles();
    } catch (e) {
      setMsg(readError(e).msg);
    }
  }

  async function act(path: string, label: string) {
    if (!user) return;
    setMsg("");
    try {
      if (path === "reset-password") {
        const r = await api<{ temporary_password: string }>(`/api/v1/users/${user.id}/reset-password`, { method: "POST" });
        setTemp(r.temporary_password);
      } else if (path === "disable" || path === "enable") {
        const r = await api(`/api/v1/admin/users/${user.id}`, {
          method: "PATCH",
          body: { version: user.version, status: path === "disable" ? "disabled" : "active" },
        });
        onSaved(pendingNote(r) || `User ${path === "disable" ? "disabled" : "enabled"}.`);
      } else {
        await api(`/api/v1/users/${user.id}/${path}`, { method: "POST" });
        setMsg(`${label} done.`);
      }
    } catch (e) {
      setMsg(readError(e).msg);
    }
  }

  return (
    <Drawer title={user ? `User ${user.username}` : "New user"} onClose={onClose} onSubmit={save} saving={saving} err={msg}>
      <Grid>
        <Fld label="User name" req help="3 to 40 characters: small letters, digits, . _ -" htmlFor="u_name">
          <input id="u_name" value={v.username} disabled={!!user} onChange={(e) => setV({ ...v, username: e.target.value })} />
        </Fld>
        <Fld label="Display name" req htmlFor="u_disp">
          <input id="u_disp" value={v.display_name} onChange={(e) => setV({ ...v, display_name: e.target.value })} />
        </Fld>
        <Fld label="E-mail" htmlFor="u_mail">
          <input id="u_mail" type="email" value={v.email} onChange={(e) => setV({ ...v, email: e.target.value })} />
        </Fld>
        <Fld label="Home office" htmlFor="u_off">
          <LookupSelect id="u_off" name="offices" value={v.home_office_id ?? ""} onChange={(x) => setV({ ...v, home_office_id: x })} />
        </Fld>
        <Fld label="Linked employee" help="Needed for self service." htmlFor="u_emp" wide>
          <EmployeePick id="u_emp" value={v.employee_id ?? ""} label={empLabel} onChange={(x, l) => {
            setV({ ...v, employee_id: x });
            setEmpLabel(l);
          }} />
        </Fld>
        {user && signIn ? (
          <>
            <Fld label="Sign-in" help="Windows sign-in works only when the server has single sign-on switched on." htmlFor="u_auth">
              <select id="u_auth" value={auth.auth_source} disabled={user.username === "superadmin"} onChange={(e) => setAuth({ ...auth, auth_source: e.target.value })}>
                <option value="local">HRMS password</option>
                <option value="sso">Windows account only</option>
                <option value="both">Windows account or HRMS password</option>
              </select>
            </Fld>
            <Fld label="Windows account" help={String.raw`domain\user, e.g. rakub\karim`} req={auth.auth_source !== "local"} htmlFor="u_sso">
              <input id="u_sso" value={auth.sso_subject} disabled={user.username === "superadmin"} onChange={(e) => setAuth({ ...auth, sso_subject: e.target.value })} />
            </Fld>
          </>
        ) : null}
      </Grid>
      {user ? (
        <>
          <div className="sec">Roles</div>
          <div className="tw">
            <table>
              <thead>
                <tr>
                  <th>Role</th>
                  <th>Scope</th>
                  <th>From</th>
                  <th>Current</th>
                </tr>
              </thead>
              <tbody>
                {assign.length ? (
                  assign.map((a) => (
                    <tr key={a.id}>
                      <td>{a.role_name_en}</td>
                      <td>
                        {SCOPES.find(([k]) => k === a.scope_kind)?.[1] ?? a.scope_kind}
                        {a.scope_office_name_en ? ` · ${a.scope_office_name_en}` : ""}
                      </td>
                      <td>{a.valid_from}</td>
                      <td>{a.is_current ? "Yes" : "No"}</td>
                    </tr>
                  ))
                ) : (
                  <tr>
                    <td colSpan={4} className="muted">
                      No role yet.
                    </td>
                  </tr>
                )}
              </tbody>
            </table>
          </div>
          <div className="cond">
            <select aria-label="Role" value={role.role_id} onChange={(e) => setRole({ ...role, role_id: e.target.value })}>
              <option value="">Role…</option>
              {roles.map((r) => (
                <option key={r.id} value={r.id}>
                  {r.name_en}
                </option>
              ))}
            </select>
            <select aria-label="Scope" value={role.scope_kind} onChange={(e) => setRole({ ...role, scope_kind: e.target.value })}>
              {SCOPES.map(([k, t]) => (
                <option key={k} value={k}>
                  {t}
                </option>
              ))}
            </select>
            {role.scope_kind === "office_tree" || role.scope_kind === "own_office" ? (
              <LookupSelect name="offices" value={role.scope_office_id} onChange={(x) => setRole({ ...role, scope_office_id: x })} />
            ) : null}
            <button type="button" className="btn sm pri" onClick={addRole}>
              + Give role
            </button>
          </div>
          <div className="sec">Account</div>
          <div className="acts">
            <span>
              Status: <Pill v={user.status[0]?.toUpperCase() + user.status.slice(1)} />
            </span>
            <button type="button" className="btn sm" onClick={() => act("reset-password", "Reset password")}>
              Reset password
            </button>
            <button type="button" className="btn sm" onClick={() => act("unlock", "Unlock")}>
              Unlock
            </button>
            {user.status === "disabled" ? (
              <button type="button" className="btn sm" onClick={() => act("enable", "Enable")}>
                Enable
              </button>
            ) : (
              <button type="button" className="btn sm bad" onClick={() => act("disable", "Disable")}>
                Disable
              </button>
            )}
          </div>
          {temp ? (
            <p style={{ marginTop: 10 }}>
              Temporary password (shown once; the user must change it at first sign-in): <b style={{ userSelect: "all" }}>{temp}</b>
            </p>
          ) : null}
        </>
      ) : null}
    </Drawer>
  );
}

function Users({ roles, onMsg }: { roles: Role[]; onMsg: (m: string) => void }) {
  const { can } = useSession();
  const [q, setQ] = useState("");
  const [data, setData] = useState<Page<UserRow> | null>(null);
  const [open, setOpen] = useState<UserRow | null | "new">(null);
  const [tick, setTick] = useState(0);
  useEffect(() => {
    let alive = true;
    const t = window.setTimeout(() => {
      api<Page<UserRow>>("/api/v1/admin/users", { query: { q: q.trim(), page_size: 100, sort: "username" } })
        .then((p) => alive && setData(p))
        .catch((e: unknown) => alive && onMsg(readError(e).msg));
    }, 250);
    return () => {
      alive = false;
      window.clearTimeout(t);
    };
  }, [q, tick, onMsg]);
  return (
    <>
      <div className="q">
        <input placeholder="Search user name, display name or e-mail" value={q} onChange={(e) => setQ(e.target.value)} style={{ flex: 1 }} aria-label="Search users" />
        <button className="btn pri" disabled={!can("users_roles", "create")} onClick={() => setOpen("new")}>
          + New user
        </button>
      </div>
      <div className="sp8" />
      <div className="tw">
        <table>
          <thead>
            <tr>
              <th>User name</th>
              <th>Display name</th>
              <th>E-mail</th>
              <th>Last sign-in</th>
              <th>Status</th>
              <th />
            </tr>
          </thead>
          <tbody>
            {(data?.items ?? []).map((u) => (
              <tr key={u.id}>
                <td>{u.username}</td>
                <td>{u.display_name}</td>
                <td>{u.email}</td>
                <td>{u.last_login_at ? fmtTs(u.last_login_at) : ""}</td>
                <td>
                  <Pill v={u.status[0]?.toUpperCase() + u.status.slice(1)} />
                </td>
                <td style={{ textAlign: "right" }}>
                  <button className="btn sm" onClick={() => setOpen(u)}>
                    Open
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {open ? (
        <UserDrawer
          user={open === "new" ? null : open}
          roles={roles}
          onClose={() => setOpen(null)}
          onSaved={(m) => {
            setOpen(null);
            onMsg(m);
            setTick((x) => x + 1);
          }}
        />
      ) : null}
    </>
  );
}

export function RolesPage() {
  const { can } = useSession();
  const [roles, setRoles] = useState<Role[]>([]);
  const [tab, setTab] = useState<"perm" | "users">("perm");
  const [name, setName] = useState("");
  const [msg, setMsg] = useState("");
  const [tick, setTick] = useState(0);

  useEffect(() => {
    api<Page<Role>>("/api/v1/admin/roles", { query: { page_size: 200, "f.active.eq": "true" } })
      .then((p) => setRoles(p.items))
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [tick]);

  async function addRole() {
    const n = name.trim();
    if (!n) return;
    const code = n.toLowerCase().replace(/[^a-z0-9]+/g, "_").replace(/^_+|_+$/g, "").replace(/^(\d)/, "r_$1");
    try {
      const r = await api("/api/v1/admin/roles", { method: "POST", body: { role_code: code, name_en: n } });
      setMsg(pendingNote(r) || `Role "${n}" added. Tick its permissions below and press Save changes.`);
      setName("");
      setTick((x) => x + 1);
    } catch (e) {
      setMsg(readError(e).msg);
    }
  }

  return (
    <>
      <Head
        t="Security and Roles"
        sub="Module level and action level access per role. Field rules hide or lock single fields."
        acts={
          <>
            <input placeholder="New role name" value={name} onChange={(e) => setName(e.target.value)} aria-label="New role name" />
            <button className="btn" disabled={!can("users_roles", "create")} onClick={addRole}>
              + Add role
            </button>
          </>
        }
      />
      <div className="card" style={{ marginTop: 12 }}>
        <div className="tabs">
          <button className={`tab ${tab === "perm" ? "on" : ""}`} onClick={() => setTab("perm")}>
            Permissions
          </button>
          <button className={`tab ${tab === "users" ? "on" : ""}`} onClick={() => setTab("users")}>
            Users
          </button>
        </div>
        {msg ? <p style={{ color: "var(--muted)" }}>{msg}</p> : null}
        {tab === "perm" ? <PermissionGrid roles={roles} onMsg={setMsg} /> : <Users roles={roles} onMsg={setMsg} />}
      </div>
    </>
  );
}
