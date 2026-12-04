import type { ReactNode } from "react";

/** Page heading, as head() in the design file. */
export function Head({ t, sub, acts }: { t: string; sub?: ReactNode; acts?: ReactNode }) {
  return (
    <div className="head">
      <div>
        <h2>{t}</h2>
        <p>{sub ?? ""}</p>
      </div>
      <div className="acts">{acts}</div>
    </div>
  );
}

const W = /Pending|Open|Requested|Draft|Suspended|Submitted|Deferred|PRL/i;
const B = /Terminated|Dismissed|Rejected|Resigned|Cancel/i;
const O = /Employed|Approved|Passed|Settled|Final|Success|Accepted|Recommended/i;

/** Status pill, same colour rules as pill() in the design file. */
export function Pill({ v }: { v: string }) {
  return <span className={`pill ${B.test(v) ? "b" : W.test(v) ? "w" : O.test(v) ? "o" : ""}`}>{v}</span>;
}

/** A screen of the design that is not connected to the database yet. */
export function NotYet({ title }: { title: string }) {
  return (
    <>
      <Head t={title} sub="This screen is part of the design and will be connected in a later step." />
      <div className="card" style={{ marginTop: 12 }}>
        <p className="muted">
          The backend for this screen is not built yet, so nothing is shown here. Real data will appear once its
          API step is done.
        </p>
      </div>
    </>
  );
}
