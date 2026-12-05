"""Pure value mapping from the old HR system to this system's codes (no database).

Every function returns None when the old value cannot be mapped; the importer then
reports it. Nothing here invents a value that the old data does not hold.
"""

import re
from datetime import date

GENDER = {"male": "male", "female": "female", "third gender": "third_gender", "other": "third_gender"}
RELIGION = {
    "islam": "islam",
    "hinduism": "hinduism",
    "hindu": "hinduism",
    "buddhist": "buddhism",
    "buddhism": "buddhism",
    "christian": "christianity",
    "christianity": "christianity",
}
MARITAL = {
    "married": "married",
    "unmarried": "single",
    "single": "single",
    "widowed": "widowed",
    "divorced": "divorced",
    "separated": "separated",
}
BLOOD = {"A+", "A-", "B+", "B-", "AB+", "AB-", "O+", "O-"}

# Old status_employee -> (status_code, class_code or None for 'from designation').
STATUS = {
    "permanent": ("employed", None),
    "regular": ("employed", None),
    "active": ("employed", None),
    "temporary": ("employed", "temporary"),
    "deputation": ("employed", "deputation"),
    "suspended": ("suspended", None),
    "resign": ("resigned", None),
    "retired": ("retired", None),
    "dismissed": ("dismissed", None),
}

# Old 'official_desig' (working-as) -> post_code. Anything else -> 'other'.
POST = {
    "manager": "manager",
    "second officer": "second_officer",
    "field officer": "field_officer",
    "cashier": "cashier",
}

# Old QuotaAvailed -> quota_code.
QUOTA = {
    "freedomfighter": "freedom_fighter",
    "women": "women",
    "tribal": "tribal",
    "handicapped": "physically_challenged",
    "disabled": "physically_challenged",
    "others": "other",
}

# Spelling variants in the old 'personal.designation' that name an existing designation.
DESIGNATION_ALIAS = {
    "security gard": "security guard",
    "care taker": "caretaker",
    "sub assistant engineer": "sub-assistant engineer",
    "financial analyst": "financial analyst (so)",
    "photocopy operator": "photocopy operator",
}

# Old district spellings (office names) -> this system's geo_districts.name_en (lower case).
DISTRICT_ALIAS = {
    "bogra": "bogura",
    "chapai nawabgonj": "chapainawabganj",
    "chapainobabganj": "chapainawabganj",
    "sirajgonj": "sirajganj",
    "jessore": "jashore",
    "chittagong": "chattogram",
    "comilla": "cumilla",
    "barisal": "barishal",
}

BOARD = (
    ("rajshahi", "rajshahi"),
    ("dhaka", "dhaka"),
    ("dinajpur", "dinajpur"),
    ("jessore", "jashore"),
    ("jashore", "jashore"),
    ("chittagong", "chattogram"),
    ("chattogram", "chattogram"),
    ("comilla", "cumilla"),
    ("cumilla", "cumilla"),
    ("barisal", "barishal"),
    ("barishal", "barishal"),
    ("sylhet", "sylhet"),
    ("mymensingh", "mymensingh"),
    ("madrasa", "madrasah"),
    ("technical", "technical"),
)

MONTHS = {
    m: i
    for i, m in enumerate(
        [
            "january",
            "february",
            "march",
            "april",
            "may",
            "june",
            "july",
            "august",
            "september",
            "october",
            "november",
            "december",
        ],
        start=1,
    )
}

_SPACES = re.compile(r"\s+")


def norm(v: str | None) -> str:
    return _SPACES.sub(" ", (v or "").strip()).lower()


def as_date(v: str | None) -> date | None:
    if not v:
        return None
    try:
        d = date.fromisoformat(v[:10])
    except ValueError:
        return None
    return d if d.year >= 1900 else None


def district_code(v: str | None) -> str | None:
    v = (v or "").strip()
    return f"DS-{v.zfill(2)}" if v.isdigit() and 1 <= int(v) <= 99 else None


def blood(v: str | None) -> str | None:
    v = (v or "").strip().upper()
    v = re.sub(r"[^ABO+\-]", "", v)  # drops stray characters such as a Bengali letter
    return v if v in BLOOD else None


def outsourcing_split(name: str) -> tuple[str, bool]:
    m = re.match(r"^(.*?)\s*\(outsourcing\)\s*$", name, re.IGNORECASE)
    return (m.group(1), True) if m else (name, False)


def slug(name: str) -> str:
    s = re.sub(r"[^a-z0-9]+", "_", name.lower()).strip("_")
    if not s or not s[0].isalpha():
        s = "d_" + s
    return s[:60]


def staff_category(name_en: str, name_bn: str | None) -> str:
    n = name_en.lower()
    if n in {"managing director", "deputy managing director", "general manager"}:
        return "executive"
    officer_words = (
        "officer",
        "manager",
        "engineer",
        "analyst",
        "programmer",
        "administrat",
        "accountant",
        "operation supervisor",
    )
    if "কর্মকর্তা" in (name_bn or "") or any(w in n for w in officer_words):
        return "officer"
    return "staff"


def cadre(name_en: str) -> str:
    n = name_en.lower()
    ict = (
        "programmer",
        "system analyst",
        "network",
        "database",
        "maintenance engineer",
        "operation manager",
        "computer operation",
        "ict",
    )
    if any(w in n for w in ict):
        return "ict"
    if "engineer" in n:
        return "engineering"
    return "general"


def board_code(v: str | None) -> str | None:
    n = norm(v)
    for key, code in BOARD:
        if key in n:
            return code
    return None


def exam_level(name: str | None, rank: str | None, duration: str | None) -> str | None:
    n = norm(name).replace(".", "").replace(" ", "")
    if "phd" in n:
        return "phd"
    if "mphil" in n:
        return "mphil"
    if "dakhil" in n:
        return "dakhil"
    if "alim" in n:
        return "alim"
    if "olevel" in n:
        return "o_level"
    if "alevel" in n:
        return "a_level"
    if n.startswith("ssc"):
        return "ssc"
    if n.startswith("hsc"):
        return "hsc"
    if "diploma" in n and rank in {"2", "5"}:
        return "diploma"
    if rank == "1":
        return "ssc"
    if rank == "2":
        return "hsc"
    if rank == "3" or n.startswith(("b", "honours", "honors", "hons", "dvm", "mbbs", "llb")):
        if "pass" in n:
            return "bachelor_pass"
        if "hon" in n or "horn" in n or (duration or "").strip() == "4":
            return "bachelor_hons"
        return "bachelor_pass"
    if rank == "4" or n.startswith("m"):
        return "masters"
    if rank == "6":
        return "other"
    return None


def passing_year(session: str | None, duration: str | None) -> int | None:
    """The old screen had no passing year. A 4-digit year typed in 'duration' is used
    first; otherwise the last year of 'Session' (e.g. 2009-2010 or 2009-10)."""
    d = (duration or "").strip()
    if d.isdigit() and len(d) == 4 and 1940 <= int(d) <= date.today().year:
        return int(d)
    m = re.match(r"^\s*(\d{4})\s*[-/]\s*(\d{2,4})\s*$", session or "")
    if m:
        end = m.group(2)
        year = int(end) if len(end) == 4 else int(m.group(1)[:2] + end)
        if year < int(m.group(1)):
            year += 100
        return year
    m = re.match(r"^\s*(\d{4})\s*$", session or "")
    return int(m.group(1)) if m else None


def result(level: str, raw: str | None) -> tuple[str, str | None, int | None, int | None] | None:
    """(result_type, result_text, gpa_x100, gpa_scale_x100) or None when there is no result."""
    if not raw:
        return None
    try:
        value = float(raw)
    except ValueError:
        value = None
    university = level in {"bachelor_pass", "bachelor_hons", "masters", "mphil", "phd", "diploma"}
    if value is not None and 0 < value <= 5:
        scale = 400 if university and value <= 4 else 500
        return ("cgpa" if university else "gpa", None, round(value * 100), scale)
    n = raw.lower()
    if "class" in n:
        kind = "class"
    elif "div" in n:
        kind = "division"
    elif "pass" in n:
        kind = "pass"
    elif re.match(r"^\s*(1st|2nd|3rd|first|second|third)\b", n):
        kind = "class" if university else "division"
    else:
        kind = "grade"
    return (kind, raw, None, None)


def pf_index(v: str | None) -> tuple[str, str] | None:
    m = re.match(r"^\s*([A-Za-z])\s*-\s*(\d+)\s*$", v or "")
    return (m.group(1).upper(), f"{m.group(1).upper()}-{int(m.group(2))}") if m else None


def diploma_month(year: str | None, month: str | None) -> date | None:
    if not (year and year.isdigit() and month):
        return None
    m = MONTHS.get(month.strip().lower())
    return date(int(year), m, 1) if m else None


def digits(v: str | None) -> str | None:
    d = re.sub(r"\D", "", v or "")
    return d or None


def poisha(v: str | None) -> int | None:
    """Whole taka as typed in the old system ('52480', '52,480/-') -> poisha; 0 or text -> None."""
    raw = re.sub(r"[,\s]|/-$", "", (v or "").strip())
    if not raw.isdigit() or int(raw) == 0:
        return None
    return int(raw) * 100


def yes_no(v: str | None) -> str | None:
    return {"yes": "yes", "no": "no"}.get(norm(v))


def whole(v: str | None, low: int = 0, high: int = 32767) -> int | None:
    raw = (v or "").strip()
    return int(raw) if raw.isdigit() and low <= int(raw) <= high else None
