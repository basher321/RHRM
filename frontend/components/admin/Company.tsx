"use client";

// Company Profile (company(), signCards() and coPreview() in the design): logo, organisation
// details, sign-in page text, signatures by position and company seals, with a live
// preview. Saved through /api/v1/admin/company (spec 911); the sign-in page, sidebar,
// report files and letters use it.

import { useCallback, useEffect, useState, type ReactNode } from "react";
import { api, upload } from "@/lib/api";
import { readError } from "@/lib/errors";
import { CO, setCompany, type PublicProfile } from "@/lib/company";
import { useSession } from "@/lib/session";
import { Head } from "../Screen";

const SLOTS = ["Prepared by", "Checked by", "Verified by HRD", "Dealing officer", "Head of HRD", "Approved by", "Authorized signatory", "Issued by", "Countersigned by"];
const SEALCATS = ["Order", "Letter", "Certificate", "Form", "Statement", "Notice", "Report", "Payslip"];
const POSOPT = ["Managing Director", "Deputy Managing Director", "General Manager", "Deputy General Manager", "Manager", "Head of HRD", "HR Officer", "Accounts Officer"];

interface Profile extends PublicProfile {
  version: string;
}
interface Sig {
  id: string;
  position_en: string;
  person_name: string | null;
  slots: string[];
  sort_order: number;
  version: string;
}
interface Seal {
  id: string;
  name_en: string;
  categories: string[];
  version: string;
}

type Form = Record<string, string>;
const FIELDS = ["name_en", "name_bn", "short_name", "dept_line", "description_line", "address", "phone", "email", "website", "signin_headline", "signin_intro", "signin_slogan"] as const;

// The design's defaults (CO_DEF), used by "Reset to default".
const DEFAULTS: Form = {
  name_en: CO.nameEn,
  name_bn: CO.nameBn,
  short_name: CO.short,
  dept_line: CO.dept,
  description_line: CO.descBn,
  address: "",
  phone: CO.phone,
  email: "",
  website: "",
  signin_headline: CO.tagline,
  signin_intro: CO.intro,
  signin_slogan: CO.slogan,
};

const formOf = (p: Profile): Form => Object.fromEntries(FIELDS.map((k) => [k, String(p[k] ?? "")]));
const imgUrl = (kind: "signature" | "seal", id: string) => `/api/v1/company/images/${kind}/${id}`;

/** readImg() of the design: scale down, optionally make the white background transparent, PNG. */
function readImg(file: File, max: number, clean: boolean): Promise<Blob> {
  return new Promise((resolve, reject) => {
    if (file.size > 4e6) return reject(new Error("Image is too large (max 4 MB)."));
    const rd = new FileReader();
    rd.onload = () => {
      const im = new Image();
      im.onload = () => {
        const iw = im.naturalWidth || 200;
        const ih = im.naturalHeight || 100;
        const k = Math.min(1, max / Math.max(iw, ih));
        const w = Math.max(1, Math.round(iw * k));
        const h = Math.max(1, Math.round(ih * k));
        const cv = document.createElement("canvas");
        cv.width = w;
        cv.height = h;
        const cx = cv.getContext("2d");
        if (!cx) return reject(new Error("This image could not be read."));
        cx.drawImage(im, 0, 0, w, h);
        if (clean) {
          const id = cx.getImageData(0, 0, w, h);
          const q = id.data;
          for (let i = 0; i < q.length; i += 4) {
            const mn = Math.min(q[i] ?? 0, q[i + 1] ?? 0, q[i + 2] ?? 0);
            if (mn > 225) q[i + 3] = 0;
            else if (mn > 180) q[i + 3] = Math.round((q[i + 3] ?? 255) * (225 - mn) / 45);
          }
          cx.putImageData(id, 0, 0);
        }
        cv.toBlob((b) => (b ? resolve(b) : reject(new Error("This image could not be read."))), "image/png");
      };
      im.onerror = () => reject(new Error("This image could not be read."));
      im.src = String(rd.result);
    };
    rd.readAsDataURL(file);
  });
}

function ChkList({ list, sel, onToggle }: { list: string[]; sel: string[]; onToggle: (v: string, on: boolean) => void }) {
  return (
    <div className="sg-chk">
      {list.map((x) => (
        <label key={x}>
          <input type="checkbox" checked={sel.includes(x)} onChange={(e) => onToggle(x, e.target.checked)} /> {x}
        </label>
      ))}
    </div>
  );
}

function F({ k, l, h, wide, ph, v, set }: { k: string; l: string; h: string; wide?: boolean; ph?: string; v: Form; set: (f: Form) => void }) {
  return (
    <div className="fld" style={wide ? { gridColumn: "1/-1" } : undefined}>
      <label htmlFor={`co_${k}`}>{l}</label>
      <input id={`co_${k}`} value={v[k] ?? ""} placeholder={ph ?? ""} onChange={(e) => set({ ...v, [k]: e.target.value })} />
      <small>{h}</small>
    </div>
  );
}

export function CompanyPage() {
  const { can } = useSession();
  const canEdit = can("system_parameters", "edit");
  const [p, setP] = useState<Profile | null>(null);
  const [v, setV] = useState<Form>(DEFAULTS);
  const [wm, setWm] = useState(true);
  const [sigs, setSigs] = useState<Sig[]>([]);
  const [seals, setSeals] = useState<Seal[]>([]);
  const [sd, setSd] = useState({ pos: "", name: "", slots: [] as string[], clean: true, file: null as File | null });
  const [ld, setLd] = useState({ name: "", cats: [] as string[], clean: false, file: null as File | null });
  const [msg, setMsg] = useState("");
  const [err, setErr] = useState("");

  const publish = (x: Profile) => {
    setP(x);
    setCompany(x);
  };

  const load = useCallback(async () => {
    try {
      const [prof, s, l] = await Promise.all([
        api<Profile>("/api/v1/admin/company"),
        api<Sig[]>("/api/v1/admin/company/signatures"),
        api<Seal[]>("/api/v1/admin/company/seals"),
      ]);
      setP(prof);
      setV(formOf(prof));
      setWm(prof.watermark);
      setSigs(s);
      setSeals(l);
    } catch (e) {
      setErr(readError(e).msg);
    }
  }, []);
  useEffect(() => {
    void load();
  }, [load]);

  const run = async (f: () => Promise<void>, ok: string) => {
    setErr("");
    setMsg("");
    try {
      await f();
      setMsg(ok);
    } catch (e) {
      setErr(e instanceof Error && !("status" in e) ? e.message : readError(e).msg);
    }
  };

  const save = () =>
    run(async () => {
      if (!p) return;
      const body: Record<string, unknown> = { version: p.version };
      for (const k of FIELDS) if ((v[k] ?? "") !== String(p[k] ?? "")) body[k] = v[k] || (k === "name_en" || k === "short_name" ? v[k] : null);
      if (wm !== p.watermark) body.watermark = wm;
      publish(await api<Profile>("/api/v1/admin/company", { method: "PATCH", body }));
    }, "Company profile saved");

  const uploadLogo = (file: File | undefined) =>
    file &&
    run(async () => {
      if (file.size > 4e6) throw new Error("Logo file is too large (max 4 MB).");
      const fd = new FormData();
      fd.append("file", file);
      publish(await upload<Profile>("/api/v1/admin/company/logo", fd));
    }, "Logo saved");

  const removeLogo = () => run(async () => publish(await api<Profile>("/api/v1/admin/company/logo/remove", { method: "POST" })), "Logo removed");

  const addSig = () =>
    run(async () => {
      if (!sd.pos.trim()) throw new Error("Enter the position, for example Manager.");
      if (!sd.file) throw new Error("Choose the signature image.");
      if (!sd.slots.length) throw new Error("Tick where this signature should be used.");
      const fd = new FormData();
      fd.append("file", await readImg(sd.file, 420, sd.clean), "signature.png");
      fd.append("position_en", sd.pos.trim());
      if (sd.name.trim()) fd.append("person_name", sd.name.trim());
      fd.append("slots", JSON.stringify(sd.slots));
      await upload("/api/v1/admin/company/signatures", fd);
      setSd({ pos: "", name: "", slots: [], clean: true, file: null });
      await load();
    }, "Signature added");

  const addSeal = () =>
    run(async () => {
      if (!ld.name.trim()) throw new Error("Enter a name for the seal.");
      if (!ld.file) throw new Error("Choose the seal image.");
      if (!ld.cats.length) throw new Error("Tick where this seal should be used.");
      const fd = new FormData();
      fd.append("file", await readImg(ld.file, 360, ld.clean), "seal.png");
      fd.append("name_en", ld.name.trim());
      fd.append("categories", JSON.stringify(ld.cats));
      await upload("/api/v1/admin/company/seals", fd);
      setLd({ name: "", cats: [], clean: false, file: null });
      await load();
    }, "Seal added");

  const patchItem = (kind: "signatures" | "seals", id: string, body: Record<string, unknown>, ok: string) =>
    run(async () => {
      await api(`/api/v1/admin/company/${kind}/${id}`, { method: "PATCH", body });
      await load();
    }, ok);
  const removeItem = (kind: "signatures" | "seals", it: { id: string; version: string }) =>
    run(async () => {
      await api(`/api/v1/admin/company/${kind}/${it.id}/deactivate`, { method: "POST", body: { version: it.version } });
      await load();
    }, kind === "signatures" ? "Signature removed" : "Seal removed");
  const moveUp = (i: number) => {
    const a = sigs[i - 1];
    const b = sigs[i];
    if (!a || !b) return;
    void run(async () => {
      await api(`/api/v1/admin/company/signatures/${b.id}`, { method: "PATCH", body: { version: b.version, sort_order: a.sort_order } });
      await api(`/api/v1/admin/company/signatures/${a.id}`, { method: "PATCH", body: { version: a.version, sort_order: b.sort_order + (a.sort_order === b.sort_order ? 1 : 0) } });
      await load();
    }, "Order changed");
  };

  const logo = p?.has_logo ? `/api/v1/public/company/logo?v=${encodeURIComponent(p.updated_at)}` : CO.logo;
  const contact = [v.phone && "Tel: " + v.phone, v.email, v.website].filter(Boolean).join(" · ");
  const sigFor = (slot: string) => sigs.find((g) => g.slots.includes(slot));
  const signRow = (slots: string[]): ReactNode => (
    <div style={{ display: "flex", justifyContent: "space-around", gap: 16, marginTop: 30, flexWrap: "wrap" }}>
      {slots.map((x) => {
        const g = sigFor(x);
        return (
          <div key={x} style={{ textAlign: "center", minWidth: 140, flex: 1, maxWidth: 230 }}>
            <div style={{ height: 52, display: "flex", alignItems: "flex-end", justifyContent: "center" }}>
              {g ? <img src={imgUrl("signature", g.id)} alt="" style={{ maxHeight: 50, maxWidth: 160, objectFit: "contain" }} /> : null}
            </div>
            <div style={{ borderTop: "1px solid #333", paddingTop: 4 }}>
              {x}
              {g ? (
                <>
                  <div style={{ fontSize: 10.5, color: "#444" }}>{g.person_name ?? ""}</div>
                  <div style={{ fontSize: 10.5, color: "#444" }}>{g.position_en}</div>
                </>
              ) : null}
            </div>
          </div>
        );
      })}
    </div>
  );
  const reportSeals = seals.filter((g) => g.categories.includes("Report"));

  return (
    <>
      <Head
        t="Company Profile"
        sub="Set up your organization once. The logo and details appear on the sign-in page and on every report."
        acts={
          <>
            <button className="btn" disabled={!canEdit} onClick={() => setV({ ...DEFAULTS })}>
              Reset to default
            </button>
            <button className="btn pri" disabled={!canEdit || !p} onClick={() => void save()}>
              Save profile
            </button>
          </>
        }
      />
      {err ? <p style={{ color: "var(--bad)", marginTop: 12 }}>{err}</p> : null}
      {msg ? <p className="muted" style={{ marginTop: 12 }}>{msg}</p> : null}
      <div className="grid two" style={{ marginTop: 12 }}>
        <div className="co-stack">
          <div className="card">
            <h3>Logo</h3>
            <div className="sp8" />
            <div className="co-logo">
              <div className="box">
                <img src={logo} alt="Current logo" />
              </div>
              <div>
                <label htmlFor="co_file" style={{ fontWeight: 600 }}>
                  Upload logo
                </label>
                <br />
                <input id="co_file" type="file" accept="image/png,image/jpeg" disabled={!canEdit} onChange={(e) => void uploadLogo(e.target.files?.[0])} />
                <div className="sp8" />
                <button className="btn sm" disabled={!canEdit || !p?.has_logo} onClick={() => void removeLogo()}>
                  Remove my logo
                </button>
                <p className="muted" style={{ margin: "8px 0 0" }}>
                  PNG with a transparent background looks best. It is shown on the sign-in page, the sidebar and in every report header.
                </p>
              </div>
            </div>
            <div className="sp8" />
            <label className="row">
              <input type="checkbox" checked={wm} disabled={!canEdit} onChange={(e) => setWm(e.target.checked)} /> Show the logo as a faint watermark behind every report
            </label>
          </div>
          <div className="card">
            <h3>Organization details</h3>
            <div className="sp8" />
            <div className="fg">
              <F k="name_en" l="Company name (English)*" h="Shown on the sign-in page and in report headers." ph="Company name" v={v} set={setV} />
              <F k="name_bn" l="Company name (Bangla)" h="Optional second line." v={v} set={setV} />
              <F k="short_name" l="Short name" h="Used in the sidebar." ph="ABC" v={v} set={setV} />
              <F k="dept_line" l="Department / office line" h="Appears under the name on reports." ph="Human Resources Division" v={v} set={setV} />
              <F k="description_line" l="Description line" h="Small line under the name on the sign-in page." wide v={v} set={setV} />
              <F k="address" l="Address" h="Shown on the sign-in page and in report headers." wide ph="House, Road, City" v={v} set={setV} />
              <F k="phone" l="Phone / HR support number" h="" v={v} set={setV} />
              <F k="email" l="E-mail" h="" v={v} set={setV} />
              <F k="website" l="Website" h="" wide v={v} set={setV} />
            </div>
          </div>
          <div className="card">
            <h3>Sign-in page text</h3>
            <div className="sp8" />
            <div className="fg">
              <F k="signin_headline" l="Headline" h="Shown under HR Payroll on the sign-in page." wide v={v} set={setV} />
              <div className="fld" style={{ gridColumn: "1/-1" }}>
                <label htmlFor="co_intro">Introduction paragraph</label>
                <textarea id="co_intro" rows={2} style={{ width: "100%" }} value={v.signin_intro ?? ""} onChange={(e) => setV({ ...v, signin_intro: e.target.value })} />
                <small>Short description of how your organization uses the system.</small>
              </div>
              <F k="signin_slogan" l="Top-right slogan" h="" wide v={v} set={setV} />
            </div>
          </div>
          <div className="card">
            <h3>Signatures by position</h3>
            <p className="muted" style={{ margin: "4px 0 0" }}>
              Add the signature of each authority, such as Manager or General Manager, and tick where it must appear. Every document, report and payslip that has that signature line then gets the image, name and position automatically. If two signatures are ticked for the same place, the one higher in the list is used.
            </p>
            <div className="sg-list">
              {sigs.length ? (
                sigs.map((g, i) => (
                  <div className="sg-it" key={g.id}>
                    <img src={imgUrl("signature", g.id)} alt="" />
                    <div className="bd">
                      <b>{g.position_en}</b>
                      {g.person_name ? " · " + g.person_name : ""}
                      <div className="muted" style={{ fontSize: 12, marginTop: 2 }}>
                        Added automatically at:
                      </div>
                      <ChkList
                        list={SLOTS}
                        sel={g.slots}
                        onToggle={(x, on) => {
                          const slots = on ? [...g.slots, x] : g.slots.filter((s) => s !== x);
                          if (!slots.length) return setErr("A signature must be used in at least one place.");
                          void patchItem("signatures", g.id, { version: g.version, slots }, "Signature updated");
                        }}
                      />
                    </div>
                    <div className="acts" style={{ flexDirection: "column", alignItems: "stretch" }}>
                      {i > 0 ? (
                        <button className="btn sm" type="button" disabled={!canEdit} onClick={() => moveUp(i)}>
                          Move up
                        </button>
                      ) : null}
                      <button className="btn sm bad" type="button" disabled={!canEdit} onClick={() => void removeItem("signatures", g)}>
                        Remove
                      </button>
                    </div>
                  </div>
                ))
              ) : (
                <p className="muted">No signature added yet.</p>
              )}
            </div>
            <h4>Add a signature</h4>
            <div className="fg">
              <div className="fld">
                <label htmlFor="sd_pos">
                  Position / designation <i>*</i>
                </label>
                <input id="sd_pos" list="posl" value={sd.pos} placeholder="Manager" onChange={(e) => setSd({ ...sd, pos: e.target.value })} />
                <datalist id="posl">
                  {POSOPT.map((x) => (
                    <option key={x} value={x} />
                  ))}
                </datalist>
                <small>The position is printed under the signature.</small>
              </div>
              <div className="fld">
                <label htmlFor="sd_name">Person name</label>
                <input id="sd_name" value={sd.name} onChange={(e) => setSd({ ...sd, name: e.target.value })} />
                <small>Optional. Printed under the signature.</small>
              </div>
              <div className="fld wide">
                <label htmlFor="sd_file">
                  Signature image <i>*</i>
                </label>
                <input id="sd_file" type="file" accept="image/*" onChange={(e) => setSd({ ...sd, file: e.target.files?.[0] ?? null })} />
                <label className="row" style={{ fontWeight: 400, marginTop: 6 }}>
                  <input type="checkbox" checked={sd.clean} onChange={(e) => setSd({ ...sd, clean: e.target.checked })} /> Make the white background transparent (tick this before choosing the image)
                </label>
              </div>
              <div className="fld wide">
                <label>
                  Use this signature at <i>*</i>
                </label>
                <ChkList list={SLOTS} sel={sd.slots} onToggle={(x, on) => setSd({ ...sd, slots: on ? [...sd.slots, x] : sd.slots.filter((s) => s !== x) })} />
                <small>These are the signature lines used in orders, letters, certificates, forms, statements, notices and reports.</small>
              </div>
            </div>
            <div className="acts" style={{ marginTop: 10 }}>
              <button className="btn pri" type="button" disabled={!canEdit} onClick={() => void addSig()}>
                Add signature
              </button>
            </div>
          </div>
          <div className="card">
            <h3>Company seals</h3>
            <p className="muted" style={{ margin: "4px 0 0" }}>
              Add as many seals as you need and tick the kinds of document where each one is placed automatically.
            </p>
            <div className="sg-list">
              {seals.length ? (
                seals.map((g) => (
                  <div className="sg-it seal" key={g.id}>
                    <img src={imgUrl("seal", g.id)} alt="" />
                    <div className="bd">
                      <b>{g.name_en}</b>
                      <div className="muted" style={{ fontSize: 12, marginTop: 2 }}>
                        Added automatically on:
                      </div>
                      <ChkList
                        list={SEALCATS}
                        sel={g.categories}
                        onToggle={(x, on) => {
                          const categories = on ? [...g.categories, x] : g.categories.filter((s) => s !== x);
                          if (!categories.length) return setErr("A seal must be used on at least one kind of document.");
                          void patchItem("seals", g.id, { version: g.version, categories }, "Seal updated");
                        }}
                      />
                    </div>
                    <div className="acts">
                      <button className="btn sm bad" type="button" disabled={!canEdit} onClick={() => void removeItem("seals", g)}>
                        Remove
                      </button>
                    </div>
                  </div>
                ))
              ) : (
                <p className="muted">No seal added yet.</p>
              )}
            </div>
            <h4>Add a seal</h4>
            <div className="fg">
              <div className="fld">
                <label htmlFor="ld_name">
                  Seal name <i>*</i>
                </label>
                <input id="ld_name" value={ld.name} placeholder="Official seal" onChange={(e) => setLd({ ...ld, name: e.target.value })} />
                <small>Printed under the seal.</small>
              </div>
              <div className="fld">
                <label htmlFor="ld_file">
                  Seal image <i>*</i>
                </label>
                <input id="ld_file" type="file" accept="image/*" onChange={(e) => setLd({ ...ld, file: e.target.files?.[0] ?? null })} />
                <label className="row" style={{ fontWeight: 400, marginTop: 6 }}>
                  <input type="checkbox" checked={ld.clean} onChange={(e) => setLd({ ...ld, clean: e.target.checked })} /> Make the white background transparent (tick this before choosing the image)
                </label>
              </div>
              <div className="fld wide">
                <label>
                  Place this seal on <i>*</i>
                </label>
                <ChkList list={SEALCATS} sel={ld.cats} onToggle={(x, on) => setLd({ ...ld, cats: on ? [...ld.cats, x] : ld.cats.filter((s) => s !== x) })} />
              </div>
            </div>
            <div className="acts" style={{ marginTop: 10 }}>
              <button className="btn pri" type="button" disabled={!canEdit} onClick={() => void addSeal()}>
                Add seal
              </button>
            </div>
          </div>
        </div>
        <aside className="card co-pv">
          <h3>Live preview</h3>
          <div className="sp8" />
          <div id="copv">
            <b>Sign-in page</b>
            <div className="co-lgpv" style={{ margin: "6px 0 14px" }}>
              <img src={logo} alt="" />
              <div>
                <div style={{ font: "700 18px/1.2 'Hind Siliguri',sans-serif", color: "#0e6a2c" }}>{v.name_bn}</div>
                <div style={{ font: "800 12px/1.3 sans-serif", textTransform: "uppercase" }}>{v.name_en}</div>
                <div style={{ font: "600 11px/1.4 'Hind Siliguri',sans-serif", color: "#1d3fb0" }}>{v.description_line}</div>
                {v.address ? <div style={{ fontSize: 10.5, color: "#456" }}>{v.address}</div> : null}
                <div style={{ font: "700 italic 12px sans-serif", marginTop: 6, color: "#0c5a2a" }}>{v.signin_headline}</div>
              </div>
            </div>
            <b>Report page</b>
            <div className="paper" style={{ marginTop: 6, minHeight: 200 }}>
              {wm ? (
                <div className="wm" aria-hidden="true">
                  <img src={logo} alt="" />
                </div>
              ) : null}
              <div className="pc">
                <div className="cohd">
                  <img src={logo} alt="" />
                  <div>
                    <div className="n1">{v.name_en}</div>
                    {v.name_bn ? <div className="n2">{v.name_bn}</div> : null}
                    {[v.dept_line, v.address, contact].filter(Boolean).map((x) => (
                      <div className="n3" key={x}>
                        {x}
                      </div>
                    ))}
                  </div>
                </div>
                <div className="rt">Sample report</div>
                <table style={{ width: "100%" }}>
                  <tbody>
                    <tr>
                      <th>SL</th>
                      <th>Name</th>
                      <th>Designation</th>
                    </tr>
                    <tr>
                      <td>1</td>
                      <td>Sample Employee</td>
                      <td>Officer</td>
                    </tr>
                    <tr>
                      <td>2</td>
                      <td>Sample Employee</td>
                      <td>Cashier</td>
                    </tr>
                  </tbody>
                </table>
                {signRow(["Prepared by", "Approved by"])}
                {reportSeals.length ? (
                  <div style={{ display: "flex", justifyContent: "flex-end", gap: 14, marginTop: 10, flexWrap: "wrap" }}>
                    {reportSeals.map((g) => (
                      <figure key={g.id} style={{ margin: 0, textAlign: "center" }}>
                        <img src={imgUrl("seal", g.id)} alt="" style={{ maxHeight: 86, maxWidth: 130, objectFit: "contain" }} />
                        <figcaption style={{ fontSize: 10, color: "#444" }}>{g.name_en}</figcaption>
                      </figure>
                    ))}
                  </div>
                ) : null}
              </div>
            </div>
          </div>
        </aside>
      </div>
    </>
  );
}
