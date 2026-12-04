"use client";

import { useState, type FormEvent } from "react";
import { api, ApiError } from "@/lib/api";

/** "Change my password" modal, markup from the design file. */
export function ChangePasswordModal({ onClose }: { onClose: () => void }) {
  const [p0, setP0] = useState("");
  const [p1, setP1] = useState("");
  const [p2, setP2] = useState("");
  const [err, setErr] = useState("");
  const [done, setDone] = useState(false);
  const [busy, setBusy] = useState(false);

  async function submit(e: FormEvent) {
    e.preventDefault();
    if (busy) return;
    if (p1 !== p2) {
      setErr("The two new passwords are not the same.");
      return;
    }
    setBusy(true);
    setErr("");
    try {
      await api("/api/v1/auth/change-password", { method: "POST", body: { current_password: p0, new_password: p1 } });
      setDone(true);
    } catch (x) {
      setErr(x instanceof ApiError ? x.message : "The server could not be reached.");
    } finally {
      setBusy(false);
    }
  }

  return (
    <div className="ov" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <form className="modal" style={{ maxWidth: 420 }} onSubmit={submit}>
        <div className="head">
          <h2>Change my password</h2>
          <button type="button" className="btn sm" onClick={onClose}>
            Close
          </button>
        </div>
        {done ? (
          <p>Your password has been changed.</p>
        ) : (
          <>
            <div className="fg" style={{ gridTemplateColumns: "1fr" }}>
              <div className="fld">
                <label htmlFor="p0">Current password</label>
                <input id="p0" type="password" value={p0} onChange={(e) => setP0(e.target.value)} />
                <small>Enter the password you use today.</small>
              </div>
              <div className="fld">
                <label htmlFor="p1">New password</label>
                <input id="p1" type="password" value={p1} onChange={(e) => setP1(e.target.value)} />
                <small>At least 10 characters with a number and an upper-case letter.</small>
              </div>
              <div className="fld">
                <label htmlFor="p2">Repeat new password</label>
                <input id="p2" type="password" value={p2} onChange={(e) => setP2(e.target.value)} />
              </div>
            </div>
            <p className="er" style={{ color: "var(--bad)" }}>
              {err}
            </p>
            <div className="acts" style={{ justifyContent: "flex-end" }}>
              <button className="btn pri" disabled={busy}>
                Update password
              </button>
            </div>
          </>
        )}
      </form>
    </div>
  );
}
