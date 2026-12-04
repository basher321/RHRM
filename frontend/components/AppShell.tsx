"use client";

import { useEffect, useState, type ReactNode } from "react";
import Link from "next/link";
import { usePathname, useRouter } from "next/navigation";
import { Chevron, Icon, type IconName } from "./Icon";
import { ChangePasswordModal } from "./ChangePasswordModal";
import { ACCENTS, useCompany, pageHref, pageOf } from "@/lib/company";
import { GROUPS, MOD_RESOURCE, MODS, findItem, grpOf, itemPage, type Module } from "@/lib/modules";
import { initials } from "@/lib/format";
import { readStore, setAccent, toggleTheme, useSession, writeStore } from "@/lib/session";
import { useNotifs } from "@/lib/notifs";
import { usePins } from "@/lib/pins";

const GIC: Record<string, IconName> = { g1: "users", g2: "route", g3: "calendar", g4: "wallet", g5: "bank", g6: "heart", g7: "shield", g8: "chart" };

const TITLES: Record<string, string> = {
  dash: "Dashboard",
  e360: "Employee 360",
  payroll: "Payroll",
  reports: "Report Centre",
  manpower: "Manpower Statement",
  stay3: "Long stay list",
  roles: "Security and Roles",
  audit: "Audit Trail",
  params: "Parameters",
  setup: "Setup and masters",
  backup: "Backup and Recovery",
  upload: "Data Upload",
  company: "Company Profile",
};

export function pageTitle(p: string): string {
  if (p.startsWith("crud:")) return findItem(p.slice(5))?.it.t ?? "HRMS";
  return TITLES[p] ?? "HRMS";
}

function curMod(p: string): string {
  return p.startsWith("crud:") ? (p.slice(5).split(".")[0] ?? "") : p;
}

type Pop = "notif" | "acc" | "user" | null;

export function AppShell({ children }: { children: ReactNode }) {
  const CO = useCompany();
  const { me, isAdmin, can, secondsLeft, logout } = useSession();
  const visible = (m: Module) => {
    const res = MOD_RESOURCE[m.id];
    return !res || can(res, "view");
  };
  const pathname = usePathname();
  const router = useRouter();
  const page = pageOf(pathname);
  const [col, setCol] = useState(false);
  const [side, setSide] = useState(false);
  const [og, setOg] = useState<string | null | undefined>(undefined);
  const [open, setOpen] = useState<string | null>(null);
  const [pop, setPop] = useState<Pop>(null);
  const [lang, setLang] = useState<"en" | "bn">("en");
  const [modal, setModal] = useState<"pwd" | null>(null);
  const [fresh, setFresh] = useState(true);
  const notifs = useNotifs();
  const pinned = usePins()
    .map((key) => ({ key, t: findItem(key)?.it.t }))
    .filter((p): p is { key: string; t: string } => !!p.t);
  const name = me.user.display_name;
  const sub = me.roles[0]?.scope_office_name ?? me.roles[0]?.name ?? me.user.username;

  useEffect(() => {
    setLang(readStore<string>("lang") === "bn" ? "bn" : "en");
    const t = window.setTimeout(() => setFresh(false), 1200);
    return () => window.clearTimeout(t);
  }, []);

  // Close pop-overs on an outside click and on Escape (as the design file does).
  useEffect(() => {
    if (!pop) return;
    const onDown = (e: MouseEvent) => {
      if (!(e.target as Element).closest("[data-pop]")) setPop(null);
    };
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") setPop(null);
    };
    document.addEventListener("mousedown", onDown);
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("mousedown", onDown);
      document.removeEventListener("keydown", onKey);
    };
  }, [pop]);

  useEffect(() => {
    setSide(false);
    setPop(null);
    window.scrollTo(0, 0);
  }, [pathname]);

  const modLabel = (m: { t: string; bn: string }) => (lang === "bn" ? m.bn : m.t);
  const openGroup = og !== undefined && og !== null ? og : (grpOf(curMod(page))?.id ?? null);

  const ni = (p: string, icn: IconName, t: string) => (
    <Link key={p} className={`ni ${page === p ? "on" : ""}`} href={pageHref(p)} title={t}>
      <Icon n={icn} />
      <span className="lbl">{t}</span>
    </Link>
  );

  function clickModule(m: Module) {
    const first = m.items[0];
    if (!first) return;
    setOpen(open === m.id ? null : m.id);
    router.push(pageHref(itemPage(m, first)));
  }

  const left = secondsLeft;

  return (
    <div id="app" className={`pgin${fresh ? " fresh" : ""}`} data-pg={page}>
      <div className={`app ${col ? "col" : ""}`}>
        <aside className={`side ${side ? "open" : ""}`} id="side">
          <div className="brand">
            <div className="logo" style={{ background: "#fff", boxShadow: "0 2px 8px rgba(0,0,0,.12)", padding: 3 }}>
              {/* eslint-disable-next-line @next/next/no-img-element */}
              <img src={CO.logo} alt="" style={{ width: "100%", height: "100%", objectFit: "contain" }} />
            </div>
            <div className="lbl">
              <b>{CO.short}</b>
              <span>HR and Payroll</span>
            </div>
          </div>
          <nav className="nav" aria-label="Main navigation">
            <div className="ns lbl">Main</div>
            {ni("dash", "grid", "Dashboard")}
            {ni("e360", "search", "Employee 360")}
            {pinned.length ? <div className="ns lbl">My menu</div> : null}
            {pinned.map((p) => ni("crud:" + p.key, "star", p.t))}
            <div className="ns lbl">Modules by group</div>
            {GROUPS.map((g) => {
              const ms = g.m.map((id) => MODS.find((m) => m.id === id)).filter((m): m is Module => !!m && visible(m));
              if (!ms.length) return null;
              const isOpen = openGroup === g.id;
              const has = ms.some((m) => m.id === curMod(page));
              return (
                <div key={g.id} style={{ display: "contents" }}>
                  <button
                    className={`ni ${has && !isOpen ? "soft" : ""}`}
                    aria-expanded={isOpen}
                    title={g.t}
                    onClick={() => setOg(isOpen ? "" : g.id)}
                  >
                    <Icon n={GIC[g.id] ?? "list"} />
                    <span className="lbl">{lang === "bn" ? g.bn : g.t}</span>
                    <Chevron />
                  </button>
                  {isOpen ? (
                    <div className="gl">
                      {ms.map((m) => (
                        <div key={m.id} style={{ display: "contents" }}>
                          <button className={`ni ${curMod(page) === m.id ? "on" : ""}`} onClick={() => clickModule(m)}>
                            <span>{modLabel(m)}</span>
                          </button>
                          {open === m.id && m.items.length > 1
                            ? m.items.map((it) => {
                                const p = itemPage(m, it);
                                return (
                                  <Link key={it.id} className={`ni sub ${page === p ? "on" : ""}`} href={pageHref(p)}>
                                    {it.t}
                                  </Link>
                                );
                              })
                            : null}
                        </div>
                      ))}
                    </div>
                  ) : null}
                </div>
              );
            })}
            {isAdmin ? (
              <>
                <div className="ns lbl">Settings</div>
                {ni("company", "bank", "Company Profile")}
                {ni("roles", "lock", "Security and Roles")}
                {ni("audit", "list", "Audit Trail")}
                {ni("params", "sliders", "Parameters")}
                {ni("backup", "db", "Backup and Recovery")}
                {ni("upload", "db", "Data Upload")}
              </>
            ) : null}
          </nav>
          <div className="sb-bld" aria-hidden="true" />
          <div className="sb-card">
            <div className="av" style={{ cursor: "default" }}>{initials(name)}</div>
            <div className="lbl" style={{ minWidth: 0 }}>
              <b>{name}</b>
              <small>
                {me.user.username} · {sub}
              </small>
            </div>
          </div>
        </aside>
        <div className={`scrim ${side ? "on" : ""}`} onClick={() => setSide(false)} />
        <div className="main">
          <header className="top">
            <button className="ib desk" aria-label="Collapse sidebar" onClick={() => setCol(!col)}>
              <Icon n="panel" />
            </button>
            <button className="ib mob" aria-label="Menu" onClick={() => setSide(!side)}>
              <Icon n="panel" />
            </button>
            <h1 className="ttl">{pageTitle(page)}</h1>
            <button className="sp-pill" onClick={() => router.push("/e360")}>
              <Icon n="search" />
              <span>Search pages, find an employee…</span>
              <kbd>Ctrl K</kbd>
            </button>
            <span className="sp" />
            <span className="chip" id="idle">
              Auto-lock in {Math.floor(left / 60)}:{String(left % 60).padStart(2, "0")}
            </span>
            <div className="pw" data-pop>
              <button className="ib" data-pop aria-label="Notifications" onClick={() => setPop(pop === "notif" ? null : "notif")}>
                <Icon n="bell" />
                {notifs.length ? <span className="dot" /> : null}
              </button>
              {pop === "notif" ? (
                <div className="pop" data-pop>
                  <h4>Notifications</h4>
                  {notifs.length ? (
                    notifs.map((x) => (
                      <Link key={x.t} className="pi" href={pageHref(x.p)}>
                        <Icon n={x.i} />
                        <span>
                          <b>{x.t}</b>
                          <small>{x.s}</small>
                        </span>
                      </Link>
                    ))
                  ) : (
                    <p className="muted" style={{ padding: 8 }}>Nothing needs attention.</p>
                  )}
                </div>
              ) : null}
            </div>
            <div className="pw desk" data-pop>
              <button className="ib" data-pop aria-label="Appearance" onClick={() => setPop(pop === "acc" ? null : "acc")}>
                <Icon n="palette" />
              </button>
              {pop === "acc" ? (
                <div className="pop" data-pop style={{ width: 260 }}>
                  <h4>Accent colour</h4>
                  <div className="swr">
                    {ACCENTS.map(([c, n]) => (
                      <button
                        key={c}
                        className={`sw ${c === (readStore<string>("acc") ?? "#4f46e5") ? "on" : ""}`}
                        style={{ background: c }}
                        title={n}
                        aria-label={n}
                        onClick={() => {
                          setAccent(c);
                          setPop(null);
                        }}
                      />
                    ))}
                  </div>
                  <button className="pi" onClick={() => { toggleTheme(); setPop(null); }}>
                    <Icon n="moon" />
                    <span>Switch light or dark</span>
                  </button>
                  <button
                    className="pi"
                    onClick={() => {
                      const l = lang === "bn" ? "en" : "bn";
                      setLang(l);
                      writeStore("lang", l);
                      setPop(null);
                    }}
                  >
                    <Icon n="list" />
                    <span>{lang === "bn" ? "Show English names" : "বাংলা মডিউল নাম"}</span>
                  </button>
                </div>
              ) : null}
            </div>
            <div className="pw" data-pop>
              <button className="av" data-pop aria-label="Account menu" onClick={() => setPop(pop === "user" ? null : "user")}>
                {initials(name)}
              </button>
              {pop === "user" ? (
                <div className="pop" data-pop>
                  <div className="row" style={{ padding: 8 }}>
                    <div className="av" style={{ cursor: "default" }}>{initials(name)}</div>
                    <div>
                      <b>{name}</b>
                      <div className="muted" style={{ fontSize: 12 }}>
                        {me.user.username} · {sub}
                      </div>
                    </div>
                  </div>
                  <h4>Roles</h4>
                  {me.roles.map((r) => (
                    <div key={r.code + r.scope_kind} className="pi" style={{ cursor: "default" }}>
                      <Icon n="users" />
                      <span>
                        <b>{r.name}</b>
                        <small>{r.scope_office_name ?? r.scope_kind.replace(/_/g, " ")}</small>
                      </span>
                    </div>
                  ))}
                  <h4>Account</h4>
                  <button className="pi" onClick={() => { setPop(null); setModal("pwd"); }}>
                    <Icon n="key" />
                    <span>Change my password</span>
                  </button>
                  <button className="pi" onClick={() => void logout()}>
                    <Icon n="out" />
                    <span>Sign out</span>
                  </button>
                </div>
              ) : null}
            </div>
          </header>
          <div id="view">{children}</div>
        </div>
      </div>
      <nav className="tabbar" aria-label="Quick navigation">
        {(
          [
            ["dash", "grid", "Home"],
            ["e360", "search", "Ask"],
            ["crud:emp.emp", "users", "People"],
            ["payroll", "wallet", "Pay"],
          ] as [string, IconName, string][]
        ).map(([p, i, t]) => (
          <button key={p} className={page === p ? "on" : ""} onClick={() => router.push(pageHref(p))}>
            <Icon n={i} />
            {t}
          </button>
        ))}
        <button onClick={() => setSide(!side)}>
          <Icon n="more" />
          More
        </button>
      </nav>
      <div id="modal">{modal === "pwd" ? <ChangePasswordModal onClose={() => setModal(null)} /> : null}</div>
    </div>
  );
}
