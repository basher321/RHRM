"use client";

import { useEffect, useState } from "react";
import { countOf } from "./api";
import { addYears, todayIso } from "./format";
import type { IconName } from "@/components/Icon";

export interface Notif {
  t: string;
  s: string;
  p: string;
  i: IconName;
}

/** Bell items, as in the design file: approvals waiting, upcoming PRL starts. */
export function useNotifs(): Notif[] {
  const [n, setN] = useState<Notif[]>([]);
  useEffect(() => {
    let alive = true;
    const today = todayIso();
    Promise.allSettled([
      countOf("/api/v1/approvals/inbox"),
      countOf("/api/v1/employees", { "f.prl_start_date.between": `${today},${addYears(today, 1)}` }),
    ]).then(([inbox, prl]) => {
      if (!alive) return;
      const out: Notif[] = [];
      if (inbox.status === "fulfilled" && inbox.value > 0)
        out.push({ t: `${inbox.value} entries waiting for approval`, s: "Open the dashboard to review", p: "dash", i: "check" });
      if (prl.status === "fulfilled" && prl.value > 0)
        out.push({ t: `${prl.value} employee${prl.value > 1 ? "s" : ""} start PRL within 12 months`, s: "Prepare PRL sanction", p: "crud:sup.prl", i: "calendar" });
      setN(out);
    });
    return () => {
      alive = false;
    };
  }, []);
  return n;
}
