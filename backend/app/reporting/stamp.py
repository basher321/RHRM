"""The letterhead and the date / time / operator stamp printed on every report file and
letter (spec 41 C), and the value formats shared by the renderers."""

import datetime as dt
from dataclasses import dataclass, field
from decimal import Decimal
from typing import Any

from psycopg import AsyncConnection

from app.db import fetch_all, fetch_one

HIDDEN_SUFFIXES = ("_enc", "_hash")


@dataclass(frozen=True)
class SignBlock:
    """An authority's signature for a signature line (Company Profile, spec 911)."""

    position: str
    person_name: str
    storage_key: str


@dataclass(frozen=True)
class SealBlock:
    name: str
    categories: tuple[str, ...]
    storage_key: str


@dataclass(frozen=True)
class Letterhead:
    """From hr.company_profile (spec 911); address_en is kept for the older renderers."""

    name_en: str
    name_bn: str
    address_en: str
    logo_key: str
    lines: tuple[str, ...] = ()
    watermark: bool = False
    signatures: dict[str, SignBlock] = field(default_factory=dict)
    seals: tuple[SealBlock, ...] = ()

    def seals_for(self, category: str) -> list[SealBlock]:
        return [s for s in self.seals if category in s.categories]


@dataclass(frozen=True)
class Stamp:
    """'Printed by <username> (<display name>) on DD-Mon-YYYY HH:MM, Run <run no>'; the
    renderers add 'Page x of y'."""

    username: str
    display_name: str
    at_local: str
    run_no: str

    def text(self) -> str:
        return f"Printed by {self.username} ({self.display_name}) on {self.at_local}, Run {self.run_no}"


@dataclass
class ReportData:
    """Everything a renderer needs: title, parameters used, columns (name, label) and rows."""

    title: str
    letterhead: Letterhead
    stamp: Stamp
    columns: list[tuple[str, str]]
    rows: list[dict[str, Any]]
    params: dict[str, Any] = field(default_factory=dict)
    images: dict[str, str] = field(default_factory=dict)  # storage key -> data URL

    def param_text(self) -> str:
        parts = [
            f"{k.replace('_', ' ').capitalize()}: {fmt_param(v)}"
            for k, v in self.params.items()
            if v not in (None, "", {})
        ]
        return "; ".join(parts)


def fmt_param(v: Any) -> str:
    if isinstance(v, dict):
        return " to ".join(str(x) for x in v.values() if x)
    return str(v)


_PROFILE_SQL = (
    "SELECT name_en, name_bn, dept_line, address, phone, email, website, logo_storage_key, watermark"
    " FROM hr.company_profile WHERE id = 1"
)
_PARAMS_SQL = (
    "SELECT hr.param('org_name_en') AS name_en, hr.param('org_name_bn') AS name_bn,"
    " hr.param('org_address_en') AS address, hr.param('org_logo_storage_key') AS logo_storage_key"
)
_SIGNATURES_SQL = (
    "SELECT position_en, person_name, storage_key, slots FROM hr.company_signatures"
    " WHERE is_active ORDER BY sort_order, created_at"
)
_SEALS_SQL = (
    "SELECT name_en, categories, storage_key FROM hr.company_seals"
    " WHERE is_active ORDER BY sort_order, created_at"
)


async def letterhead(conn: AsyncConnection[Any]) -> Letterhead:
    """The Company Profile (falls back to the org_* parameters when the profile row is
    missing). For each signature line, the first active signature in order is used."""
    row = await fetch_one(conn, _PROFILE_SQL) or await fetch_one(conn, _PARAMS_SQL) or {}
    contact = " · ".join(
        x
        for x in (f"Tel: {row['phone']}" if row.get("phone") else "", row.get("email"), row.get("website"))
        if x
    )
    lines = tuple(str(x) for x in (row.get("dept_line"), row.get("address"), contact) if x)
    signatures: dict[str, SignBlock] = {}
    for sig in await fetch_all(conn, _SIGNATURES_SQL):
        for slot in sig["slots"]:
            signatures.setdefault(
                slot, SignBlock(sig["position_en"], sig["person_name"] or "", sig["storage_key"])
            )
    seals = tuple(
        SealBlock(r["name_en"], tuple(r["categories"]), r["storage_key"])
        for r in await fetch_all(conn, _SEALS_SQL)
    )
    return Letterhead(
        str(row.get("name_en") or "Rajshahi Krishi Unnayan Bank"),
        str(row.get("name_bn") or ""),
        str(row.get("address") or ""),
        str(row.get("logo_storage_key") or ""),
        lines,
        bool(row.get("watermark")),
        signatures,
        seals,
    )


def run_no(run_id: Any) -> str:
    """A short, readable run number: the first 8 characters of the run id, in capitals."""
    return str(run_id).replace("-", "")[:8].upper()


def visible_columns(names: list[str]) -> list[str]:
    """Never render encrypted or hashed values (spec 41 C)."""
    return [n for n in names if not n.endswith(HIDDEN_SUFFIXES)]


def label_of(name: str, labels: dict[str, Any] | None = None) -> str:
    entry = (labels or {}).get(name)
    if isinstance(entry, dict) and entry.get("en"):
        return str(entry["en"])
    text = name.removesuffix("_poisha").removesuffix("_en").replace("_", " ").strip()
    return text[:1].upper() + text[1:]


def is_money(name: str) -> bool:
    return name.endswith("_poisha")


def taka(poisha: Any) -> Decimal:
    """Poisha (integer) -> taka with 2 decimals, exactly."""
    return (Decimal(int(poisha)) / 100).quantize(Decimal("0.01"))


def bd_group(n: int) -> str:
    """Bangladesh digit grouping: 1234567 -> '12,34,567'."""
    s = str(abs(n))
    if len(s) > 3:
        head, tail = s[:-3], s[-3:]
        parts = []
        while len(head) > 2:
            parts.insert(0, head[-2:])
            head = head[:-2]
        if head:
            parts.insert(0, head)
        s = ",".join(parts) + "," + tail
    return ("-" if n < 0 else "") + s


def money_text(poisha: Any) -> str:
    """12,34,567.00 (taka, Bangladesh grouping)."""
    if poisha is None:
        return ""
    p = int(poisha)
    whole, frac = divmod(abs(p), 100)
    return ("-" if p < 0 else "") + bd_group(whole) + f".{frac:02d}"


def cell_text(name: str, value: Any) -> str:
    """Display text of one value for PDF / HTML / DOCX / CSV."""
    if value is None:
        return ""
    if is_money(name) and isinstance(value, int | Decimal) and not isinstance(value, bool):
        return money_text(value)
    if isinstance(value, bool):
        return "Yes" if value else "No"
    if isinstance(value, dt.datetime):
        return value.astimezone(dt.timezone(dt.timedelta(hours=6))).strftime("%d-%b-%Y %H:%M")
    if isinstance(value, dt.date):
        return value.strftime("%d-%b-%Y")
    if isinstance(value, list | dict):
        return ", ".join(str(x) for x in value) if isinstance(value, list) else str(value)
    return str(value)
