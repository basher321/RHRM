"use client";

// Manpower Statement (manpower() in the design): one page with four tabs - seniority list,
// post wise, age wise and the promotion / transfer statement - and "3+ Years at One Place"
// (stay3()). Read-only lists from the register API (spec 35), printed with the design's
// print preview.

import { useCallback, useEffect, useState } from "react";
import { api, type Page } from "@/lib/api";
import { readError } from "@/lib/errors";
import { fmtD } from "@/lib/format";
import { PrintPreview, type PrintData } from "./PrintPreview";
import { Head } from "./Screen";

type Row = Record<string, unknown>;
interface Col {
  t: string;
  k: string;
  date?: boolean;
  num?: boolean;
}

const NAME: Col = { t: "Name (English)", k: "name_en" };
const DESIG: Col = { t: "Designation", k: "designation_name_en" };
const PLACE: Col = { t: "Place of Posting", k: "office_name_en" };
const DOB: Col = { t: "Date of Birth", k: "date_of_birth", date: true };

const TABS: { id: string; t: string; key: string; cols: Col[] }[] = [
  { id: "sen", t: "Seniority list", key: "man.sen", cols: [NAME, DESIG, PLACE, DOB, { t: "Age", k: "age_text" }] },
  { id: "post", t: "Post wise", key: "man.post", cols: [{ t: "Post", k: "post_name_en" }, NAME, DESIG, PLACE, { t: "Age", k: "age_years" }] },
  { id: "age", t: "Age wise", key: "man.age", cols: [NAME, DESIG, PLACE, DOB, { t: "Age", k: "age_text" }] },
  { id: "pt", t: "Promotion / transfer statement", key: "man.pt", cols: [NAME, DESIG, PLACE, { t: "Posted Since", k: "effective_from", date: true }, { t: "Tenure (yrs)", k: "tenure_years", num: true }] },
];

const show = (r: Row, c: Col) => {
  const v = r[c.k];
  if (v === null || v === undefined) return "";
  return c.date ? fmtD(String(v)) : String(v);
};

/** All rows of a read-only register list, 200 at a time ("Load more"). */
function useRows(key: string) {
  // Rows and the next page belong to one list key; another key starts again at page 1.
  const [state, setState] = useState<{ key: string; rows: Row[]; more: boolean; page: number }>({ key, rows: [], more: false, page: 1 });
  const [msg, setMsg] = useState("");
  const page = state.key === key ? state.page : 1;
  const load = useCallback(() => {
    api<Page<Row>>(`/api/v1/registers/${key}`, { query: { page, page_size: 200 } })
      .then((p) => {
        setState((old) => ({ key, rows: page === 1 || old.key !== key ? p.items : [...old.rows, ...p.items], more: p.has_more, page }));
        setMsg("");
      })
      .catch((e: unknown) => setMsg(readError(e).msg));
  }, [key, page]);
  useEffect(load, [load]);
  const rows = state.key === key ? state.rows : [];
  return { rows, more: state.key === key && state.more, msg, next: () => setState((s) => ({ ...s, page: s.page + 1 })) };
}

function Table({ cols, rows, more, next, msg }: { cols: Col[]; rows: Row[]; more: boolean; next: () => void; msg: string }) {
  return (
    <>
      {msg ? <p className="muted">{msg}</p> : null}
      <div className="tw">
        <table>
          <thead>
            <tr>
              <th>SL</th>
              {cols.map((c) => (
                <th key={c.k} className={c.num ? "n" : undefined}>
                  {c.t}
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {rows.map((r, i) => (
              <tr key={String(r.id ?? i)}>
                <td>{i + 1}</td>
                {cols.map((c) => (
                  <td key={c.k} className={c.num ? "n" : undefined}>
                    {show(r, c)}
                  </td>
                ))}
              </tr>
            ))}
            {rows.length === 0 ? (
              <tr>
                <td colSpan={cols.length + 1} className="muted">
                  None.
                </td>
              </tr>
            ) : null}
          </tbody>
        </table>
      </div>
      {more ? (
        <div className="acts" style={{ marginTop: 8 }}>
          <button className="btn" onClick={next}>
            Load more
          </button>
        </div>
      ) : null}
    </>
  );
}

const printOf = (title: string, cols: Col[], rows: Row[]): PrintData => ({
  title,
  cols: ["SL", ...cols.map((c) => c.t)],
  rows: rows.map((r, i) => [String(i + 1), ...cols.map((c) => show(r, c))]),
});

export function ManpowerPage() {
  const [tab, setTab] = useState(TABS[0]!);
  const data = useRows(tab.key);
  const [print, setPrint] = useState<PrintData | null>(null);
  return (
    <>
      <Head
        t="Manpower Statement"
        sub="Computed live from the employee register (employed staff only)."
        acts={
          <button className="btn" onClick={() => setPrint(printOf(`Manpower Statement - ${tab.t}`, tab.cols, data.rows))}>
            Print / Export
          </button>
        }
      />
      <div className="card" style={{ marginTop: 12 }}>
        <div className="tabs">
          {TABS.map((x) => (
            <button key={x.id} className={"tab" + (x.id === tab.id ? " on" : "")} onClick={() => setTab(x)}>
              {x.t}
            </button>
          ))}
        </div>
        <Table cols={tab.cols} {...data} />
      </div>
      {print ? <PrintPreview data={print} onClose={() => setPrint(null)} /> : null}
    </>
  );
}

const STAY_COLS: Col[] = [
  { t: "Name", k: "name_en" },
  { t: "Designation", k: "designation" },
  { t: "Place of Posting", k: "office" },
  { t: "Posted since", k: "stay_since", date: true },
  { t: "Years", k: "stay_years", num: true },
];

export function Stay3Page() {
  const data = useRows("trf.stay3");
  const [print, setPrint] = useState<PrintData | null>(null);
  const years = data.rows[0]?.threshold_years ?? 3;
  const title = `Employees at one place for ${String(years)}+ years`;
  return (
    <>
      <Head
        t={title}
        sub="The threshold is a parameter (Administration › Parameters)."
        acts={
          <button className="btn" onClick={() => setPrint(printOf(title, STAY_COLS, data.rows))}>
            Print / Export
          </button>
        }
      />
      <div className="card" style={{ marginTop: 12 }}>
        <Table cols={STAY_COLS} {...data} />
      </div>
      {print ? <PrintPreview data={print} onClose={() => setPrint(null)} /> : null}
    </>
  );
}
