"use client";

import { useEffect, useState, type FormEvent } from "react";
import { useRouter } from "next/navigation";
import { api, ApiError, setCsrf } from "@/lib/api";
import { BRANCHES, useCompany } from "@/lib/company";
import { Icon } from "@/components/Icon";
import { takeLoginMessage, toggleTheme } from "@/lib/session";

interface LoginResponse {
  user: { id: string; username: string; display_name: string };
  must_change_password: boolean;
  password_expired: boolean;
  csrf_token: string;
}

type Mode = "login" | "request" | "change";

function Leaf({ n }: { n: number }) {
  const id = `lfl${n}`;
  return (
    <svg className={`lg-leaf l${n}`} viewBox="0 0 150 150" aria-hidden="true">
      <defs>
        <linearGradient id={id} x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" stopColor="#7fd05a" />
          <stop offset="1" stopColor="#2f9a3e" />
        </linearGradient>
      </defs>
      <path d="M6 144C0 70 40 12 140 6c6 70-34 128-134 138z" fill={`url(#${id})`} />
      <path d="M10 140C50 100 90 60 132 14" stroke="#e8ffd8" strokeOpacity=".55" strokeWidth="2" fill="none" />
    </svg>
  );
}

function GoldSwoosh({ id, viewBox, d }: { id: string; viewBox: string; d: string }) {
  return (
    <svg viewBox={viewBox} aria-hidden="true">
      <defs>
        <linearGradient id={id} x1="0" y1="0" x2="1" y2="0">
          <stop offset="0" stopColor="#f6d44a" stopOpacity="0" />
          <stop offset=".5" stopColor="#f2b705" />
          <stop offset="1" stopColor="#f6d44a" />
        </linearGradient>
      </defs>
      <path d={d} fill={`url(#${id})`} />
    </svg>
  );
}

const TILE_ICONS: [string, string, string][] = [
  [
    '<path d="M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2"/><circle cx="9" cy="7" r="4"/><path d="M22 21v-2a4 4 0 0 0-3-3.87"/><path d="M16 3.13a4 4 0 0 1 0 7.75"/>',
    "Employee",
    "Management",
  ],
  [
    '<path d="M21 7.5V6a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h3.5"/><path d="M16 2v4"/><path d="M8 2v4"/><path d="M3 10h5"/><path d="M17.5 17.5 16 16.3V14"/><circle cx="16" cy="16" r="6"/>',
    "Attendance",
    "Management",
  ],
  [
    '<path d="M19 7V4a1 1 0 0 0-1-1H5a2 2 0 0 0 0 4h15a1 1 0 0 1 1 1v4h-3a2 2 0 0 0 0 4h3a1 1 0 0 0 1-1v-2a1 1 0 0 0-1-1"/><path d="M3 5v14a2 2 0 0 0 2 2h15a1 1 0 0 0 1-1v-4"/>',
    "Salary &",
    "Payroll",
  ],
  ['<path d="M3 3v16a2 2 0 0 0 2 2h16"/><path d="M18 17V9"/><path d="M13 17V5"/><path d="M8 17v-3"/>', "Reports &", "Analytics"],
];

export default function LoginPage() {
  const CO = useCompany();
  const router = useRouter();
  const [mode, setMode] = useState<Mode>("login");
  const [id, setId] = useState("");
  const [pw, setPw] = useState("");
  const [br, setBr] = useState("");
  const [err, setErr] = useState("");
  const [msg, setMsg] = useState("");
  const [busy, setBusy] = useState(false);
  const [dark, setDark] = useState(false);
  const [p1, setP1] = useState("");
  const [p2, setP2] = useState("");

  useEffect(() => {
    setDark(document.documentElement.dataset.theme === "dark");
    setMsg(takeLoginMessage());
  }, []);

  async function doLogin(e: FormEvent) {
    e.preventDefault();
    if (busy) return;
    if (!id.trim() || !pw) {
      setErr("The user ID or password is not correct.");
      return;
    }
    if (!br) {
      setErr("Choose your office.");
      return;
    }
    setBusy(true);
    setErr("");
    try {
      const r = await api<LoginResponse>("/api/v1/auth/login", { method: "POST", body: { username: id.trim(), password: pw } });
      setCsrf(r.csrf_token);
      if (r.must_change_password || r.password_expired) {
        setMode("change");
        setMsg(r.password_expired ? "Your password has expired. Choose a new one." : "Choose a new password before you continue.");
        return;
      }
      router.replace("/");
    } catch (x) {
      setErr(x instanceof ApiError ? x.message : "The server could not be reached.");
    } finally {
      setBusy(false);
    }
  }

  async function doChange(e: FormEvent) {
    e.preventDefault();
    if (busy) return;
    if (p1 !== p2) {
      setErr("The two new passwords are not the same.");
      return;
    }
    setBusy(true);
    setErr("");
    try {
      await api("/api/v1/auth/change-password", { method: "POST", body: { current_password: pw, new_password: p1 } });
      router.replace("/");
    } catch (x) {
      setErr(x instanceof ApiError ? x.message : "The server could not be reached.");
    } finally {
      setBusy(false);
    }
  }

  function requestAccess(e: FormEvent) {
    e.preventDefault();
    setErr("Access requests are not available yet. Ask your System Admin for an account.");
  }

  const form =
    mode === "request" ? (
      <>
        <h2>Request access</h2>
        <p>Your System Admin reviews every request.</p>
        <form autoComplete="off" onSubmit={requestAccess}>
          <label htmlFor="rqn">Full name</label>
          <input id="rqn" name="n" required />
          <label htmlFor="rqe">Employee ID</label>
          <input id="rqe" name="e" placeholder="Employee ID" required />
          <label htmlFor="rqb">Office</label>
          <select id="rqb" name="b">
            {BRANCHES.map((b) => (
              <option key={b}>{b}</option>
            ))}
          </select>
          <label htmlFor="rqm">E-mail</label>
          <input id="rqm" name="m" type="email" required />
          <div className="lg-err">{err}</div>
          <button className="lg-go">Send request</button>
        </form>
        <button className="lg-link" onClick={() => { setMode("login"); setErr(""); }}>
          ← Back to sign in
        </button>
      </>
    ) : mode === "change" ? (
      <>
        <h2>Change password</h2>
        <p>At least 10 characters with a number and an upper-case letter.</p>
        {msg ? <div className="lg-ok">{msg}</div> : null}
        <form autoComplete="off" onSubmit={doChange}>
          <label htmlFor="np1">New password</label>
          <input id="np1" type="password" value={p1} onChange={(e) => setP1(e.target.value)} />
          <label htmlFor="np2">Repeat new password</label>
          <input id="np2" type="password" value={p2} onChange={(e) => setP2(e.target.value)} />
          <div className="lg-err" role="alert">{err}</div>
          <button className="lg-go" disabled={busy}>Update password</button>
        </form>
      </>
    ) : (
      <>
        <h2>Sign in</h2>
        <p>Use your HR user ID and choose your office.</p>
        {msg ? <div className="lg-ok">{msg}</div> : null}
        <form autoComplete="off" onSubmit={doLogin}>
          <label htmlFor="lgi">User ID</label>
          <input id="lgi" value={id} onChange={(e) => setId(e.target.value)} placeholder="HRM-0147" />
          <label htmlFor="lgp">Password</label>
          <input id="lgp" type="password" value={pw} onChange={(e) => setPw(e.target.value)} />
          <label htmlFor="lgb">Office</label>
          <select id="lgb" value={br} onChange={(e) => setBr(e.target.value)}>
            <option value="">Select office…</option>
            {BRANCHES.map((b) => (
              <option key={b}>{b}</option>
            ))}
          </select>
          <div className="lg-err" role="alert">{err}</div>
          <button className="lg-go" disabled={busy}>Sign in</button>
        </form>
        <button className="lg-link" onClick={() => { setMode("request"); setErr(""); }}>
          New here? Request access
        </button>
      </>
    );

  return (
    <div id="app" className="pgin" data-pg="login">
      <div className="lg">
        <button
          className="lg-theme"
          type="button"
          aria-label={dark ? "Switch to light mode" : "Switch to dark mode"}
          title={dark ? "Light mode" : "Dark mode"}
          onClick={() => {
            toggleTheme();
            setDark(document.documentElement.dataset.theme === "dark");
          }}
        >
          <Icon n={dark ? "sun" : "moon"} />
        </button>
        <div className="lg-bg">
          {[1, 2, 3, 4].map((n) => (
            <Leaf key={n} n={n} />
          ))}
        </div>
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img className="lg-bld" src={CO.building} alt="" />
        <svg className="lg-wave" viewBox="0 0 1440 110" preserveAspectRatio="none" aria-hidden="true">
          <path d="M0 52C260 100 620 78 1000 62C1200 54 1340 30 1440 4V110H0Z" fill="#0b5a2a" />
          <path d="M0 38C260 90 620 66 1000 48C1200 40 1340 16 1440 -6" fill="none" stroke="#f2b705" strokeWidth="5" strokeLinecap="round" />
          <path d="M0 52C260 100 620 78 1000 62C1200 54 1340 30 1440 4V110H0Z" fill="#117a35" opacity=".55" />
        </svg>
        <div className="lg-slogan">
          {CO.slogan}
          <GoldSwoosh id="gds" viewBox="0 0 150 14" d="M2 12C40 2 100 0 148 5C100 5 45 8 2 12Z" />
        </div>
        <div className="lg-wrap">
          <section>
            <div className="lg-brand">
              {/* eslint-disable-next-line @next/next/no-img-element */}
              <img className="lg-seal" src={CO.logo} alt={`${CO.nameEn} logo`} />
              <i className="lg-sep" />
              <div>
                <div className="bn">{CO.nameBn}</div>
                <div className="en">{CO.nameEn}</div>
                <div className="bn2">{CO.descBn}</div>
                {CO.address ? <div className="lg-addr">{CO.address}</div> : null}
              </div>
            </div>
            <div className="lg-hr">
              <span className="a">HR</span> <span className="b">Payroll</span>
              <GoldSwoosh id="gdh" viewBox="0 0 340 60" d="M4 58C70 6 220 -8 336 14C225 8 90 20 4 58Z" />
            </div>
            <div className="lg-sub">{CO.tagline}</div>
            <p className="lg-p">{CO.intro}</p>
            <div className="lg-tiles">
              {TILE_ICONS.map(([svg, a, b]) => (
                <div className="lg-tile" key={a}>
                  <svg viewBox="0 0 24 24" aria-hidden="true" dangerouslySetInnerHTML={{ __html: svg }} />
                  {a}
                  <br />
                  {b}
                </div>
              ))}
            </div>
          </section>
          <section className="lg-card">{form}</section>
        </div>
        <div className="lg-foot">
          <span>
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M20 13c0 5-3.5 7.5-7.66 8.95a1 1 0 0 1-.67-.01C7.5 20.5 4 18 4 13V6a1 1 0 0 1 1-1c2 0 4.5-1.2 6.24-2.72a1.17 1.17 0 0 1 1.52 0C14.51 3.81 17 5 19 5a1 1 0 0 1 1 1z" />
              <path d="m9 12 2 2 4-4" />
            </svg>
            Secure &amp; Trusted
            <i />
            {CO.nameEn}
          </span>
          <span>
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M3 11h3a2 2 0 0 1 2 2v3a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-5Zm0 0a9 9 0 1 1 18 0m0 0v5a2 2 0 0 1-2 2h-1a2 2 0 0 1-2-2v-3a2 2 0 0 1 2-2h3Z" />
              <path d="M21 16v2a4 4 0 0 1-4 4h-5" />
            </svg>
            HR Support: &nbsp;{CO.phone}
          </span>
        </div>
      </div>
    </div>
  );
}
