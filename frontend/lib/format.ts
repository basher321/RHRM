// Display helpers, same output as the design file (money, fmtD, initials).

const TZ = "Asia/Dhaka";

/** Taka from poisha, e.g. 3504000 -> "৳ 35,040". */
export const moneyPoisha = (poisha: number): string =>
  "৳ " + Math.round((Number(poisha) || 0) / 100).toLocaleString("en-IN");

/** "22 Nov 2026" for an ISO date or timestamp. */
export function fmtD(s: string | null | undefined): string {
  if (!s) return "";
  const d = new Date(s.length === 10 ? s + "T00:00:00" : s);
  return isNaN(d.getTime()) ? s : d.toLocaleDateString("en-GB", { day: "2-digit", month: "short", year: "numeric", timeZone: s.length === 10 ? undefined : TZ });
}

export function fmtTs(s: string): string {
  const d = new Date(s);
  return isNaN(d.getTime())
    ? s
    : d.toLocaleDateString("en-GB", { timeZone: TZ }) + " " + d.toLocaleTimeString("en-GB", { timeZone: TZ });
}

/** Today in Dhaka as YYYY-MM-DD. */
export function todayIso(): string {
  return new Date().toLocaleDateString("en-CA", { timeZone: TZ });
}

export function addYears(iso: string, y: number): string {
  const [yy, mm, dd] = iso.split("-").map(Number);
  return `${String((yy ?? 0) + y).padStart(4, "0")}-${String(mm).padStart(2, "0")}-${String(dd).padStart(2, "0")}`;
}

export const initials = (n: string): string =>
  n
    .split(" ")
    .filter((w) => w && !/^(md\.?|mst\.?)$/i.test(w))
    .slice(0, 2)
    .map((w) => w[0])
    .join("")
    .toUpperCase();

export function greeting(): string {
  const hr = new Date().getHours();
  return hr < 12 ? "Good morning" : hr < 17 ? "Good afternoon" : "Good evening";
}

/** First name as the design shows it ("Md. Abdur Rahman" -> "Abdur"). */
export function firstName(n: string): string {
  const p = n.split(" ");
  return (p[0] === "Md." ? p[1] : p[0]) ?? n;
}
