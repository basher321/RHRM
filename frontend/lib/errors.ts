import { ApiError } from "./api";

/** Field errors and a message from an API error (spec 32 error body). */
export function readError(e: unknown): { msg: string; fields: Record<string, string> } {
  if (!(e instanceof ApiError)) return { msg: "The server could not be reached.", fields: {} };
  const fields: Record<string, string> = {};
  const d = e.detail as unknown;
  if (Array.isArray(d)) {
    // invalid_input: [{loc: ["body", "field", ...], message}]
    for (const item of d as { loc?: unknown[]; message?: string }[]) {
      const loc = (item.loc ?? []).filter((x) => typeof x === "string" && x !== "body") as string[];
      const k = loc.join(".");
      if (k && !fields[k]) fields[k] = item.message ?? "Not valid.";
    }
  } else if (d && typeof d === "object") {
    const o = d as { fields?: unknown; field?: unknown };
    if (Array.isArray(o.fields)) for (const f of o.fields) if (typeof f === "string") fields[f] = "Required.";
    if (typeof o.field === "string") fields[o.field] = e.message;
  }
  const msg = e.code === "invalid_input" && Object.keys(fields).length ? "Please correct the marked fields." : e.message;
  return { msg, fields };
}
