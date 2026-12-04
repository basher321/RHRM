// Field help texts kept in the database (hr.field_help, GET /api/v1/field-help?screen=).
// A screen code is the register key (e.g. "emp.emp", "set.offices"); the field name is the
// form field key. Loaded once per screen and cached for the session.

import { useEffect, useState } from "react";
import { api } from "./api";

export interface HelpRow {
  id: string;
  screen_code: string;
  field_name: string;
  help_en: string;
  help_bn: string | null;
}

const cache = new Map<string, Promise<HelpRow[]>>();

export function loadFieldHelp(screen: string, fresh = false): Promise<HelpRow[]> {
  if (fresh) cache.delete(screen);
  let p = cache.get(screen);
  if (!p) {
    p = api<HelpRow[]>("/api/v1/field-help", { query: { screen } }).catch(() => []);
    cache.set(screen, p);
  }
  return p;
}

/** field name -> help text of one screen (empty until loaded, or when no screen). */
export function useFieldHelp(screen: string | undefined): Record<string, string> {
  const [map, setMap] = useState<Record<string, string>>({});
  useEffect(() => {
    if (!screen) return;
    let live = true;
    loadFieldHelp(screen).then((rows) => {
      if (live) setMap(Object.fromEntries(rows.map((r) => [r.field_name, r.help_en])));
    });
    return () => {
      live = false;
    };
  }, [screen]);
  return map;
}
