"use client";

// Print preview (printModal() in the design): company heading, title, print stamp with
// operator ID, the table, signature lines and the record count. "Copy as table text"
// copies tab-separated text for Excel or Word; the browser's Print prints the paper.

import { useState } from "react";
import { CO } from "@/lib/company";
import { useSession } from "@/lib/session";
import { Dialog } from "./Form";

export interface PrintData {
  title: string;
  cols: string[];
  rows: string[][];
  note?: string;
}

function stamp(): string {
  const d = new Date();
  return d.toLocaleDateString("en-GB", { timeZone: "Asia/Dhaka" }) + " " + d.toLocaleTimeString("en-GB", { timeZone: "Asia/Dhaka" });
}

export function CoHead() {
  const lines = [CO.dept, CO.address, CO.phone ? "Tel: " + CO.phone : ""].filter(Boolean);
  return (
    <div className="cohd">
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img src={CO.logo} alt="" />
      <div>
        <div className="n1">{CO.nameEn}</div>
        {CO.nameBn ? <div className="n2">{CO.nameBn}</div> : null}
        {lines.map((x) => (
          <div className="n3" key={x}>
            {x}
          </div>
        ))}
      </div>
    </div>
  );
}

export function SignRow({ slots }: { slots: string[] }) {
  return (
    <div style={{ display: "flex", justifyContent: "space-around", gap: 16, marginTop: 30, flexWrap: "wrap" }}>
      {slots.map((x) => (
        <div key={x} style={{ textAlign: "center", minWidth: 140, flex: 1, maxWidth: 230 }}>
          <div style={{ height: 52 }} />
          <div style={{ borderTop: "1px solid #333", paddingTop: 4 }}>{x}</div>
        </div>
      ))}
    </div>
  );
}

export function PrintPreview({ data, onClose }: { data: PrintData; onClose: () => void }) {
  const { me } = useSession();
  const [copied, setCopied] = useState(false);
  const fs = data.cols.length > 12 ? 8.5 : data.cols.length > 9 ? 9.5 : 11;
  const copy = async () => {
    const text = [["SL", ...data.cols], ...data.rows.map((r, i) => [String(i + 1), ...r])]
      .map((r) => r.map((c) => c.replace(/[\t\n]/g, " ")).join("\t"))
      .join("\n");
    try {
      await navigator.clipboard.writeText(text);
      setCopied(true);
    } catch {
      setCopied(false);
    }
  };
  return (
    <Dialog
      title="Print preview"
      wide
      onClose={onClose}
      acts={
        <>
          <button className="btn" onClick={copy}>
            {copied ? "Copied" : "Copy as table text"}
          </button>
          <button className="btn" onClick={() => window.print()}>
            Print
          </button>
        </>
      }
    >
      <p className="muted">
        Every printed document shows date, time and operator ID. {data.note ?? ""}
      </p>
      <div className="paper" id="paper">
        <div className="pc">
          <CoHead />
          <div className="rt">{data.title}</div>
          <div style={{ margin: "4px 0 8px", color: "#555" }}>
            Printed on {stamp()} · Operator ID: {me.user.username}
          </div>
          <div className="tw" style={{ border: 0 }}>
            <table style={{ fontSize: fs }}>
              <thead>
                <tr>
                  <th>SL</th>
                  {data.cols.map((c) => (
                    <th key={c}>{c}</th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {data.rows.map((r, i) => (
                  <tr key={i}>
                    <td>{i + 1}</td>
                    {r.map((c, j) => (
                      <td key={j}>{c}</td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
          <SignRow slots={["Prepared by", "Checked by", "Approved by"]} />
          <div style={{ marginTop: 8, color: "#555" }}>{data.rows.length} record(s) · End of report</div>
        </div>
      </div>
    </Dialog>
  );
}
