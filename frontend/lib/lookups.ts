"use client";

// Drop-down lists from GET /api/v1/lookups/{name}, fetched once per page load.

import { useEffect, useState } from "react";
import { api, type LookupRow } from "./api";

export type LookupName =
  | "designations"
  | "posts"
  | "employee_classes"
  | "employment_statuses"
  | "quota_types"
  | "religions"
  | "exam_levels"
  | "education_boards"
  | "geo_divisions"
  | "geo_districts"
  | "geo_thanas"
  | "offices"
  | "departments"
  | "leave_types"
  | "medical_claim_types"
  | "nominee_schemes"
  | "training_courses"
  | "pay_grades"
  | "loan_types"
  | "welfare_schemes"
  | "acr_templates"
  | "pf_accounts"
  | "training_calendars"
  | "audits"
  | "loan_applications"
  | "loans"
  | "acrs"
  | "training_institutes"
  | "training_nominations";

const cache = new Map<string, Promise<LookupRow[]>>();

export function lookup(name: LookupName): Promise<LookupRow[]> {
  let p = cache.get(name);
  if (!p) {
    p = api<LookupRow[]>(`/api/v1/lookups/${name}`).catch((e: unknown) => {
      cache.delete(name);
      throw e;
    });
    cache.set(name, p);
  }
  return p;
}

export function useLookup(name: LookupName | undefined): LookupRow[] {
  const [rows, setRows] = useState<LookupRow[]>([]);
  useEffect(() => {
    if (!name) return;
    let alive = true;
    lookup(name)
      .then((r) => alive && setRows(r))
      .catch(() => alive && setRows([]));
    return () => {
      alive = false;
    };
  }, [name]);
  return rows;
}

/** Label shown in a drop-down: designations use their short name like the design. */
export function lookupLabel(name: string, r: LookupRow): string {
  if (name === "designations" && typeof r.extra?.short_name === "string") return `${r.extra.short_name} - ${r.name_en}`;
  return r.name_en;
}
