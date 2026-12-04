"""Load the old HR system's dump into this system (spec 45).

    python -m app.cli legacy-import --dump <id.sql> --out <folder> [--commit]

Runs over the normal rakub_app connection (RAKUB_DB_DSN) as the 'superadmin' user, so
every row passes the same triggers, permission checks, row-level security and audit log
as a screen entry. NID / E-TIN / salary account go through hr.set_employee_secret and
hr.set_bank_account (encrypted with RAKUB_ENC_KEY; skipped and reported when it is not set).

Everything runs in one transaction. Without --commit it is rolled back at the end (dry run).
Each employee and each history row has its own savepoint: a row the database refuses is
written to legacy_import_problems.csv and the rest goes on. Old values are loaded as they
are; a value the old data does not hold is never made up: the row or field is reported.
Employees whose employee_no already exists are skipped, so a second run adds only what is new.
"""

import csv
import re
import uuid
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from datetime import date, timedelta
from pathlib import Path
from typing import Any

import psycopg

from app.legacy import mapping as m
from app.legacy.dump import Row, read_tables

TABLES = (
    "personal",
    "division",
    "dao",
    "zone",
    "zao",
    "branches",
    "designation",
    "transfer",
    "promotion_history",
    "reward",
    "lien",
    "spouse",
    "child",
    "education",
    "training",
    "location",
)
RAKUB = "Rajshahi Krishi Unnayan Bank"

# Old fields with no place in this system: reported as counts, not loaded.
UNMAPPED = {
    "personal": {
        "birth_district": "no birth-place column",
        "email_office": "no office e-mail column",
        "mobile_office": "no office mobile column",
        "telephone": "no telephone column",
        "father_contact": "no father contact column",
        "mother_contact": "no mother contact column",
        "passport": "no passport column",
        "birth_certificate": "no birth certificate column",
        "hobby": "no hobby column",
        "extra_curri": "no extra-curricular column",
        "guarantee_name": "no surety columns",
        "guarantee_address": "no surety columns",
        "account_security": "no cash security account column",
        "bvno": "no benevolent number column",
        "policeverification": "no police verification column",
        "st_authority": "no study permission table",
        "st_ref": "no study permission table",
        "designation_join": "joining designation is not stored apart from the posting history",
        "joiningscale": "pay fixation is not loaded (pay module rules)",
        "scale_present": "pay fixation is not loaded (pay module rules)",
        "basicpay": "pay fixation is not loaded (pay module rules)",
        "pf_rate": "PF contribution rate is not loaded",
        "status_employment": "General / ICT / Engineering stream has no employee column",
        "photo": "picture files are not in the dump",
        "signature": "signature files are not in the dump",
    },
    "spouse": {
        "sp_gender": "only the spouse name is stored",
        "sp_father": "only the spouse name is stored",
        "sp_mother": "only the spouse name is stored",
        "sp_dob": "only the spouse name is stored",
        "sp_nid": "only the spouse name is stored",
        "sp_contact": "only the spouse name is stored",
        "sp_org": "only the spouse name is stored",
        "sp_desi": "only the spouse name is stored",
    },
    "child": {"childName": "no children table"},
}


class Skip(Exception):
    """A row that cannot be loaded; the message goes to the problem report."""


@dataclass
class Report:
    problems: list[tuple[str, str, str, str, str]] = field(default_factory=list)
    loaded: Counter[str] = field(default_factory=Counter)

    def add(self, table: str, legacy_id: Any, emp_id: Any, fld: str, problem: str) -> None:
        self.problems.append((table, str(legacy_id or ""), str(emp_id or ""), fld, problem))

    def write(self, out: Path, unmapped: list[tuple[str, str, int, str]]) -> None:
        out.mkdir(parents=True, exist_ok=True)
        with open(out / "legacy_import_problems.csv", "w", newline="", encoding="utf-8") as f:
            w = csv.writer(f)
            w.writerow(["legacy_table", "legacy_id", "emp_id", "field", "problem"])
            w.writerows(self.problems)
        with open(out / "legacy_unmapped_fields.csv", "w", newline="", encoding="utf-8") as f:
            w = csv.writer(f)
            w.writerow(["legacy_table", "field", "rows_with_value", "why_not_loaded"])
            w.writerows(unmapped)


def _db_error(exc: psycopg.Error) -> str:
    return ((exc.diag.message_primary if exc.diag else None) or type(exc).__name__).strip()


class Importer:
    def __init__(self, conn: psycopg.Connection[Any], tables: dict[str, list[Row]], has_key: bool) -> None:
        self.c = conn
        self.t = tables
        self.has_key = has_key
        self.r = Report()
        self.office: dict[str, tuple[Any, str]] = {}  # office_code -> (id, level)
        self.dept: dict[str, Any] = {}  # legacy dept code -> department id
        self.desig: dict[str, Any] = {}  # normalised English name -> id
        self.post: dict[str, tuple[Any, list[str]]] = {}
        self.ids: dict[str, dict[str, Any]] = {}
        self.ho: Any = None
        self.thana: dict[tuple[str, str], str] = {}
        by_emp: dict[str, dict[str, list[Row]]] = defaultdict(lambda: defaultdict(list))
        for t in (
            "transfer",
            "promotion_history",
            "reward",
            "lien",
            "spouse",
            "child",
            "education",
            "training",
        ):
            for row in tables[t]:
                by_emp[row["emp_id"] or ""][t].append(row)
        self.by_emp = by_emp
        self.handled: set[str | None] = set()  # promotions stored as a posting split

    # helpers -----------------------------------------------------------------------------
    def one(self, q: str, p: tuple[Any, ...] = ()) -> Any:
        row = self.c.execute(q, p).fetchone()  # type: ignore[arg-type]
        return row[0] if row else None

    def guarded(self, table: str, legacy_id: Any, emp_id: Any, fld: str, q: str, p: tuple[Any, ...]) -> bool:
        try:
            with self.c.transaction():
                self.c.execute(q, p)  # type: ignore[arg-type]
        except psycopg.Error as exc:
            self.r.add(table, legacy_id, emp_id, fld, _db_error(exc))
            return False
        self.r.loaded[table if fld == "row" else f"{table}.{fld}"] += 1
        return True

    # masters -----------------------------------------------------------------------------
    def load_lookups(self) -> None:
        for code, oid, level in self.c.execute("SELECT office_code, id, office_level FROM hr.offices"):
            self.office[code] = (oid, level)
        self.ho = self.one("SELECT id FROM hr.offices WHERE office_level = 'head_office' AND is_active")
        if self.ho is None:
            raise Skip("There is no active head office in hr.offices")
        for code, did in self.c.execute("SELECT dept_code, id FROM hr.departments"):
            self.dept[code] = did
        for oid, name in self.c.execute("SELECT id, name_en FROM hr.designations"):
            self.desig[m.norm(name)] = oid
        for code, pid, levels in self.c.execute(
            "SELECT post_code, id, allowed_office_levels FROM hr.posts WHERE is_active"
        ):
            self.post[code] = (pid, list(levels))
        for table, col in (
            ("religions", "religion_code"),
            ("geo_districts", "code"),
            ("employment_statuses", "status_code"),
            ("employee_classes", "class_code"),
            ("quota_types", "quota_code"),
            ("exam_levels", "level_code"),
            ("education_boards", "board_code"),
        ):
            self.ids[table] = {k: v for k, v in self.c.execute(f"SELECT {col}, id FROM hr.{table}")}  # noqa: S608
        self.district_by_name = {
            m.norm(n): i for n, i in self.c.execute("SELECT name_en, id FROM hr.geo_districts")
        }
        for loc in self.t["location"]:
            if loc["DistrictCode"] and loc["UpazillaCode"] and loc["UpazillaName"]:
                self.thana[(loc["DistrictCode"].zfill(2), loc["UpazillaCode"].zfill(2))] = loc["UpazillaName"]

    def add_office(
        self,
        code: str,
        name_en: str,
        name_bn: str | None,
        level: str,
        parent: Any,
        src: Row | None = None,
        district: Any = None,
    ) -> None:
        if code in self.office:
            return
        try:
            with self.c.transaction():
                oid = self.one(
                    "INSERT INTO hr.offices (office_code, name_en, name_bn, office_level, parent_id,"
                    " geo_district_id, address_line, phone, email)"
                    " VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s) RETURNING id",
                    (
                        code,
                        name_en.strip(),
                        name_bn,
                        level,
                        parent,
                        district,
                        (src or {}).get("Address"),
                        (src or {}).get("Telephone"),
                        (src or {}).get("EmailId"),
                    ),
                )
        except psycopg.Error as exc:
            self.r.add("offices", code, "", "row", _db_error(exc))
            return
        self.office[code] = (oid, level)
        self.r.loaded["offices"] += 1

    def load_offices(self) -> None:
        branches = {b["code"]: b for b in self.t["branches"] if b["code"]}

        def bname(code: str, fallback: str) -> str:
            return (branches.get(code) or {}).get("name") or fallback

        # The old office list has no district. Divisions and zones are named after their
        # district town; a branch is in its zone's district.
        def district(name: str | None) -> Any:
            n = m.norm(re.sub(r"\(.*?\)", "", name or ""))
            return self.district_by_name.get(m.DISTRICT_ALIAS.get(n, n))

        zone_district: dict[str, Any] = {}

        divisions = {d["divisionId"]: d for d in self.t["division"] if d["divisionId"] != "9999"}
        for code, d in divisions.items():
            en = d["DivisionNameEn"] or code
            self.add_office(
                code,
                f"DIVISIONAL OFFICE, {en.upper()}",
                d["DivisionName"],
                "division",
                self.ho,
                d,
                district(en),
            )
        for d in self.t["dao"]:
            en = d["DivisionNameEn"] or d["divisionId"]
            self.add_office(
                d["divisionId"],
                f"DIVISIONAL AUDIT OFFICE, {en.upper()}",
                d["DivisionName"],
                "div_audit",
                self.ho,
                d,
            )
        for z in self.t["zone"]:
            if z["zoneCode"] == "9999":
                continue
            parent = self.office.get(z["DivisionID"] or "")
            if parent is None:
                self.r.add("zone", z["zoneCode"], "", "DivisionID", "parent division not found")
                continue
            zone_district[z["zoneCode"]] = district(z["Zone_en"])
            self.add_office(
                z["zoneCode"],
                bname(z["zoneCode"], z["Zone_en"] or ""),
                z["zoneName"],
                "zone",
                parent[0],
                z,
                zone_district[z["zoneCode"]],
            )
        for z in self.t["zao"]:
            code = str(z["ZaoCode"])
            parent = self.office.get("83" + (z["DivisionID"] or "")[2:])
            if parent is None:
                self.r.add("zao", code, "", "DivisionID", "parent divisional audit office not found")
                continue
            self.add_office(code, bname(code, z["Zao_en"] or ""), z["zaoName"], "zone_audit", parent[0], z)
        for b in self.t["branches"]:
            code = b["code"]
            if not code:
                continue
            if b["type"] == "1":
                parent = self.office.get(b["zone_code"] or "")
                if parent is None:
                    self.r.add("branches", code, "", "zone_code", f"zone '{b['zone_code']}' not found")
                    continue
                self.add_office(
                    code,
                    b["name"] or code,
                    None,
                    "branch",
                    parent[0],
                    district=zone_district.get(b["zone_code"] or ""),
                )
            elif b["type"] == "3":
                self.add_department(code, b["name"] or code)
            elif b["type"] == "2" and code == "9919":
                self.add_office(code, b["name"] or code, None, "training_institute", self.ho)
            elif b["type"] == "2" and code not in self.office and not code.startswith(("80", "899")):
                self.r.add(
                    "branches",
                    code,
                    "",
                    "row",
                    f"'{b['name']}' (type 2) has no matching office level; not loaded",
                )
        # Offices used by postings but missing from the old office list (posted under zone 9999 =
        # Head Office).
        for p in self.t["personal"]:
            br = p["PrPostingBr"]
            if p["PrPostingLoc"] == "1" and br and br not in self.office and p["prPostingZone"] == "9999":
                name = (p["postingplace"] or br).split(", RAKUB")[0]
                self.add_office(br, name, None, "other", self.ho)

    def add_department(self, code: str, name: str) -> None:
        if code in self.dept:
            return
        name = name.strip()
        if self.one("SELECT 1 FROM hr.departments WHERE office_id = %s AND name_en = %s", (self.ho, name)):
            name = f"{name} ({code})"
            self.r.add("branches", code, "", "name", f"department name used twice; stored as '{name}'")
        try:
            with self.c.transaction():
                did = self.one(
                    "INSERT INTO hr.departments (dept_code, name_en, office_id) VALUES (%s, %s, %s)"
                    " RETURNING id",
                    (code, name, self.ho),
                )
        except psycopg.Error as exc:
            self.r.add("departments", code, "", "row", _db_error(exc))
            return
        self.dept[code] = did
        self.r.loaded["departments"] += 1

    def load_designations(self) -> None:
        rank = int(self.one("SELECT coalesce(max(rank_order), 0) FROM hr.designations"))
        codes = {r[0] for r in self.c.execute("SELECT desig_code FROM hr.designations")}
        wanted: list[tuple[str, str | None]] = [
            (d["designation_name_eng"] or "", d["designation_name"])
            for d in sorted(self.t["designation"], key=lambda d: int(d["designation_code"] or 0))
        ]
        for p in self.t["personal"]:
            if p["designation"]:
                wanted.append((m.outsourcing_split(p["designation"])[0], None))
        for name, name_bn in wanted:
            name = " ".join(name.split())
            key = m.DESIGNATION_ALIAS.get(m.norm(name), m.norm(name))
            if not name or key in self.desig:
                continue
            code = m.slug(name)
            while code in codes:
                code += "_x"
            rank += 1
            try:
                with self.c.transaction():
                    did = self.one(
                        "INSERT INTO hr.designations (desig_code, short_name, name_en, name_bn,"
                        " staff_category,"
                        " cadre, rank_order) VALUES (%s, %s, %s, %s, %s, %s, %s) RETURNING id",
                        (code, name, name, name_bn, m.staff_category(name, name_bn), m.cadre(name), rank),
                    )
            except psycopg.Error as exc:
                self.r.add("designation", name, "", "row", _db_error(exc))
                continue
            codes.add(code)
            self.desig[key] = did
            self.r.loaded["designations"] += 1

    def designation_id(self, name: str | None) -> Any:
        base = m.norm(m.outsourcing_split(" ".join((name or "").split()))[0])
        return self.desig.get(m.DESIGNATION_ALIAS.get(base, base))

    # employees ---------------------------------------------------------------------------
    def place(self, loc: str | None, zone: str | None, br: str | None) -> tuple[Any, Any, str | None]:
        """(office_id, department_id, office_level) of an old posting code, or (None, None, None)."""
        target = br if loc == "1" else zone
        if loc == "6" and zone in self.dept:
            return self.ho, self.dept[zone], "head_office"
        if target and target in self.office:
            oid, level = self.office[target]
            return oid, None, level
        if loc in {"6", "7"}:
            return self.ho, None, "head_office"
        return None, None, None

    def address(self, p: Row, pre: str, home: Any) -> tuple[str, str | None, str | None, Any] | None:
        parts = [p[f"{pre}_house"], p[f"{pre}_vill"], p[f"{pre}_road"]]
        line = (
            ", ".join(x for x in parts if x) or p["address_present" if pre == "pre" else "address_permanent"]
        )
        if not line:
            return None
        dist = m.district_code(p[f"{pre}_dist"])
        dist_id = self.ids["geo_districts"].get(dist) if dist else None
        thana = None
        if p[f"{pre}_dist"] and p[f"{pre}_ps"]:
            thana = self.thana.get((p[f"{pre}_dist"].zfill(2), p[f"{pre}_ps"].zfill(2)))
        return line, p[f"{pre}_postoffice"], thana, dist_id or home

    def load_employees(self) -> None:
        existing = {r[0] for r in self.c.execute("SELECT employee_no FROM hr.employees")}
        file_nos = Counter(p["PersonalFileNo"] for p in self.t["personal"] if p["PersonalFileNo"])
        taken = {r[0] for r in self.c.execute("SELECT personal_file_no FROM hr.employees")}
        for p in sorted(self.t["personal"], key=lambda r: int(r["emp_id"] or 0)):
            emp = p["emp_id"]
            if emp in existing:
                self.r.loaded["employees.already_present"] += 1
                continue
            try:
                with self.c.transaction():
                    eid, start = self.employee(p, file_nos, taken)
            except Skip as exc:
                self.r.add("personal", emp, emp, "row", str(exc))
                continue
            except psycopg.Error as exc:
                self.r.add("personal", emp, emp, "row", _db_error(exc))
                continue
            self.r.loaded["employees"] += 1
            self.extras(p, eid, start)

    def employee(self, p: Row, file_nos: Counter[str | None], taken: set[str]) -> tuple[Any, date]:
        emp = p["emp_id"]
        missing = [
            k
            for k, v in (
                ("name_eng", p["name_eng"]),
                ("father_name", p["father_name"]),
                ("mother_name", p["mother_name"]),
                ("dob", m.as_date(p["dob"])),
                ("gender", p["gender"]),
                ("date_joinbank", m.as_date(p["date_joinbank"])),
            )
            if not v
        ]
        if missing:
            raise Skip(f"required in this system but empty in the old data: {', '.join(missing)}")
        dob, joining = m.as_date(p["dob"]), m.as_date(p["date_joinbank"])
        assert dob is not None and joining is not None  # noqa: S101 - checked above
        gender = m.GENDER.get(m.norm(p["gender"]))
        if gender is None:
            raise Skip(f"gender '{p['gender']}' is not male / female / third gender")
        status = m.STATUS.get(m.norm(p["status_employee"]))
        if status is None:
            raise Skip(f"status_employee '{p['status_employee']}' has no matching status")
        desig_id = self.designation_id(p["designation"])
        if desig_id is None:
            raise Skip(f"designation '{p['designation']}' is empty or unknown")
        office_id, dept_id, level = self.place(p["PrPostingLoc"], p["prPostingZone"], p["PrPostingBr"])
        if office_id is None:
            raise Skip(
                f"present posting (loc {p['PrPostingLoc']}, zone {p['prPostingZone']}, "
                f"branch {p['PrPostingBr']}) not found"
            )
        home = self.ids["geo_districts"].get(m.district_code(p["homedistrict"]) or "")
        perm = self.address(p, "per", home)
        if perm is None or perm[3] is None:
            raise Skip("permanent address or its district is empty")
        mail = self.address(p, "pre", home) or perm
        if mail[3] is None:
            mail = (*mail[:3], perm[3])

        # appointed office = the 'from' office of the earliest transfer, else the present office
        transfers = sorted(
            self.by_emp[emp]["transfer"],
            key=lambda t: m.as_date(t["date_release"]) or m.as_date(t["date_jointransfer"]) or date.max,
        )
        appointed = office_id
        if transfers:
            t0 = transfers[0]
            first = self.place(t0["trFromLoc"], t0["trFromZone"], t0["trFromBr"])[0]
            appointed = first or office_id

        file_no = p["PersonalFileNo"]
        if file_no and (file_nos[file_no] > 1 or file_no in taken):
            self.r.add(
                "personal",
                emp,
                emp,
                "PersonalFileNo",
                f"'{file_no}' is used by more than one employee; the system number is given instead",
            )
            file_no = None
        marital = m.MARITAL.get(m.norm(p["marital"]))
        blood = m.blood(p["bloodgroup"])
        if p["bloodgroup"] and blood is None:
            self.r.add(
                "personal", emp, emp, "bloodgroup", f"'{p['bloodgroup']}' is not a blood group; left empty"
            )
        religion = self.ids["religions"].get(m.RELIGION.get(m.norm(p["religion"]), ""))
        cols: dict[str, Any] = {
            "employee_no": emp,
            "personal_file_no": file_no,
            "file_post_code": self.one("SELECT hr.param('default_file_post_code')"),
            "date_of_birth": dob,
            "dob_source": "ssc",
            "gender": gender,
            "religion_id": religion,
            "blood_group": blood,
            "marital_status": marital,
            "home_district_id": home,
            "nationality": p["nationality"],
            "email": p["email_pr"],
            "mobile": p["mobile_pr"],
            "emergency_mobile": p["emergency_contact"],
            "joining_date": joining,
            "appointed_office_id": appointed,
            "confirmation_date": m.as_date(p["date_jobconfirm"]),
        }
        cols = {k: v for k, v in cols.items() if v is not None}
        names, marks = ", ".join(cols), ", ".join(["%s"] * len(cols))  # column names are fixed above
        insert = f"INSERT INTO hr.employees ({names}) VALUES ({marks}) RETURNING id"  # noqa: S608
        eid = self.one(insert, tuple(cols.values()))
        spouse = (
            next((s["sp_name"] for s in self.by_emp[emp]["spouse"] if s["sp_name"]), None) or p["sp_name"]
        )
        self.c.execute(
            "INSERT INTO hr.employee_names (employee_id, name_en, name_bn, father_name_en, mother_name_en,"
            " spouse_name_en, effective_from) VALUES (%s, %s, %s, %s, %s, %s, %s)",
            (eid, p["name_eng"], p["name_ban"], p["father_name"], p["mother_name"], spouse, dob),
        )
        for kind, a in (("permanent", perm), ("mailing", mail)):
            self.c.execute(
                "INSERT INTO hr.employee_addresses (employee_id, address_kind, line_en,"
                " post_office, thana_text,"
                " geo_district_id, effective_from) VALUES (%s, %s, %s, %s, %s, %s, %s)",
                (eid, kind, a[0], a[1], a[2], a[3], joining),
            )

        # present posting
        start = m.as_date(p["date_present"]) or joining
        if start < joining:
            self.r.add("personal", emp, emp, "date_present", f"{start} is before joining; joining date used")
            start = joining
        post_code = m.POST.get(m.norm(p["official_desig"]), "other")
        post = self.post.get(post_code)
        if post is None or level not in post[1]:
            post_code, post = "other", self.post["other"]
        order_no = next(
            (t["join_refno"] for t in transfers if m.as_date(t["date_jointransfer"]) == start), None
        )
        # Promotions in place after the present posting began: the posting is split at each
        # promotion date (designation before = the promotion's 'from', after = its 'to').
        later: dict[date, Row] = {}
        for pr in self.by_emp[emp]["promotion_history"]:
            d = m.as_date(pr["promotion_date"])
            if d and d > start:
                later[d] = pr
        steps = sorted(later.items())
        befores = [self.designation_id(pr["from_desg"]) for _, pr in steps]
        segments = [(start, desig_id, "other", order_no)]
        if steps and all(befores):
            segments = [(start, befores[0], "other", order_no)]
            for i, (d, pr) in enumerate(steps):
                after = befores[i + 1] if i + 1 < len(steps) else desig_id
                segments.append((d, after, "promotion", pr["pro_refno"]))
                self.handled.add(pr["promotion_id"])
        for i, (f, did, source, ref) in enumerate(segments):
            to = segments[i + 1][0] if i + 1 < len(segments) else None
            self.c.execute(
                "INSERT INTO hr.employee_postings (employee_id, office_id, department_id,"
                " designation_id, post_id,"
                " source, order_no, effective_from, effective_to) VALUES (%s, %s, %s, %s, %s,"
                " %s, %s, %s, %s)",
                (eid, office_id, dept_id, did, post[0], source, ref, f, to),
            )

        # class and status
        outsourced = m.outsourcing_split(p["designation"] or "")[1]
        cls = status[1] or ("outsourcing" if outsourced else "permanent")
        self.c.execute(
            "INSERT INTO hr.employee_class_history (employee_id, class_id, effective_from)"
            " VALUES (%s, %s, %s)",
            (eid, self.ids["employee_classes"][cls], joining),
        )
        code = status[0]
        retired_on = m.as_date(p["date_retirement"])
        sid = self.ids["employment_statuses"]
        if code == "employed":
            rows = [(sid["employed"], joining, None, "Legacy import")]
        elif code == "retired" and retired_on and joining < retired_on < date.today():
            rows = [
                (sid["employed"], joining, retired_on + timedelta(days=1), "Legacy import"),
                (
                    sid["retired"],
                    retired_on + timedelta(days=1),
                    None,
                    "Legacy import: retirement date of old system",
                ),
            ]
        else:
            rows = [
                (
                    sid[code],
                    joining,
                    None,
                    f"Legacy import: old status '{p['status_employee']}'; its date is not in the old system",
                )
            ]
        for status_id, f, t, why in rows:
            self.c.execute(
                "INSERT INTO hr.employee_status_history (employee_id, status_id, effective_from,"
                " effective_to, reason) VALUES (%s, %s, %s, %s, %s)",
                (eid, status_id, f, t, why),
            )
        self.c.execute("SELECT hr.refresh_employee_current(current_date, %s)", (eid,))
        return eid, start

    def extras(self, p: Row, eid: Any, start: date) -> None:
        emp = p["emp_id"]
        joining = m.as_date(p["date_joinbank"])
        # NID, E-TIN, salary account (encrypted)
        for fld, col, ok_len in (("nid", "nid", {10, 13, 17}), ("etin", "etin", {12})):
            raw = p[col]
            if not raw:
                continue
            val = m.digits(raw)
            if not self.has_key:
                self.r.add("personal", emp, emp, col, "RAKUB_ENC_KEY is not set; not stored")
            elif val is None or len(val) not in ok_len:
                self.r.add("personal", emp, emp, col, f"{len(val or '')} digits; must be {sorted(ok_len)}")
            else:
                self.guarded(
                    "personal", emp, emp, col, "SELECT hr.set_employee_secret(%s, %s, %s)", (eid, fld, val)
                )
        if p["account_salary"]:
            if not self.has_key:
                self.r.add("personal", emp, emp, "account_salary", "RAKUB_ENC_KEY is not set; not stored")
            else:
                self.guarded(
                    "personal",
                    emp,
                    emp,
                    "account_salary",
                    "SELECT hr.set_bank_account(%s, %s, NULL, %s, NULL, %s)",
                    (eid, RAKUB, p["account_salary"].strip(), joining),
                )
        # PF account
        pf = m.pf_index(p["pfno"])
        if p["pfno"] and pf is None:
            self.r.add("personal", emp, emp, "pfno", f"'{p['pfno']}' is not letter-number (e.g. F-128)")
        elif pf:
            self.guarded(
                "personal",
                emp,
                emp,
                "pfno",
                "INSERT INTO hr.pf_accounts (employee_id, alphabet, index_no, opened_on,"
                " first_posting_office_id)"
                " SELECT %s, %s, %s, %s, appointed_office_id FROM hr.employees WHERE id = %s",
                (eid, pf[0], pf[1], joining, eid),
            )
        # quotas
        quotas = set()
        if m.norm(p["FreedomFighterSelf"]) == "yes":
            quotas.add("freedom_fighter")
        q = m.QUOTA.get(m.norm(p["QuotaAvailed"]).replace(" ", ""))
        if q:
            quotas.add(q)
        for q in quotas:
            self.guarded(
                "personal",
                emp,
                emp,
                "quota",
                "INSERT INTO hr.employee_quotas (employee_id, quota_type_id) VALUES (%s, %s)",
                (eid, self.ids["quota_types"][q]),
            )
        # banking diplomas
        for exam, y, mo in (
            ("jaibb", "d_year_JAIBB", "d_month_JAIBB"),
            ("daibb", "d_year_DAIBB", "d_month_DAIBB"),
        ):
            when = m.diploma_month(p[y], p[mo])
            if when:
                self.guarded(
                    "personal",
                    emp,
                    emp,
                    exam,
                    "INSERT INTO hr.employee_banking_diplomas (employee_id, exam, part, passed_month)"
                    " VALUES (%s, %s, 'full', %s)",
                    (eid, exam, when),
                )
            elif p[y] or p[mo]:
                self.r.add("personal", emp, emp, exam, f"passing year/month '{p[y]}' '{p[mo]}' incomplete")
        self.education(emp, eid)
        self.training(emp, eid)
        self.service_book(emp, eid, start)

    def education(self, emp: str, eid: Any) -> None:
        for e in self.by_emp[emp]["education"]:
            lid = e["eduId"]
            level = m.exam_level(e["examName"], e["examRank"], e["duration"])
            year = m.passing_year(e["Session"], e["duration"])
            res = m.result(level or "", e["Result"])
            why = [
                w
                for w, bad in (
                    ("exam level", level is None),
                    ("passing year (no year in Session)", year is None),
                    ("result", res is None),
                    ("institution", not e["InsName"]),
                )
                if bad
            ]
            board = None
            if level and not why and level in {"ssc", "hsc", "jsc", "dakhil", "alim"}:
                board = self.ids["education_boards"].get(m.board_code(e["BoardUniversity"]) or "")
                if board is None:
                    why.append(f"board '{e['BoardUniversity']}'")
            if why:
                self.r.add("education", lid, emp, "row", "cannot be stored: no " + ", ".join(why))
                continue
            assert res is not None and level is not None  # noqa: S101
            uni = None if board else e["BoardUniversity"]
            self.guarded(
                "education",
                lid,
                emp,
                "row",
                "INSERT INTO hr.employee_education (employee_id, exam_level_id, exam_name, group_subject,"
                " institution, board_id, university_name, passing_year, result_type, result_text, gpa_x100,"
                " gpa_scale_x100) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)",
                (
                    eid,
                    self.ids["exam_levels"][level],
                    e["examName"] or level.upper(),
                    e["GroupSubject"],
                    e["InsName"],
                    board,
                    uni,
                    year,
                    *res,
                ),
            )

    def training(self, emp: str, eid: Any) -> None:
        for t in self.by_emp[emp]["training"]:
            title = t["trainingName"] or t["title"]
            if not title:
                self.r.add("training", t["trid"], emp, "row", "no training name")
                continue
            f, to = m.as_date(t["startDate"]), m.as_date(t["endDate"])
            if f and to and to < f:
                self.r.add(
                    "training", t["trid"], emp, "endDate", f"end {to} before start {f}; dates left empty"
                )
                f = to = None
            dur = t["duration"]
            days = int(dur) if dur and dur.isdigit() and 0 < int(dur) < 32767 else None
            self.guarded(
                "training",
                t["trid"],
                emp,
                "row",
                "INSERT INTO hr.employee_external_trainings (employee_id, course_title, institute_text,"
                " from_date, to_date, duration_value, duration_unit, duration_text, remarks)"
                " VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s)",
                (eid, title, t["placeTraining"], f, to, days, "days" if days else None, dur, t["evaluation"]),
            )

    def service_book(self, emp: str, eid: Any, start: date) -> None:
        """Old transfers, promotions, rewards and liens: the legacy service book, which
        holds entries dated before the first posting in this system."""
        entries: list[tuple[str, Any, date | None, str, str | None, str | None, str | None, str | None]] = []
        for t in self.by_emp[emp]["transfer"]:
            when = m.as_date(t["date_jointransfer"]) or m.as_date(t["date_release"])
            remarks = (
                "; ".join(
                    x
                    for x in (
                        f"Released {t['date_release']}" if t["date_release"] else None,
                        f"release ref {t['release_refno']}" if t["release_refno"] else None,
                    )
                    if x
                )
                or None
            )
            entries.append(
                (
                    "transfer",
                    t["trnsId"],
                    when,
                    f"Transfer from {t['transfer_from'] or '?'} to {t['transfer_to'] or '?'}",
                    t["transfer_to"],
                    t["designation_transfer"],
                    t["join_refno"],
                    remarks,
                )
            )
        for pr in self.by_emp[emp]["promotion_history"]:
            if pr["promotion_id"] in self.handled:
                self.r.loaded["promotion_history.as_posting"] += 1
                continue
            entries.append(
                (
                    "promotion_history",
                    pr["promotion_id"],
                    m.as_date(pr["promotion_date"]),
                    f"Promotion from {pr['from_desg'] or '?'} to {pr['to_desg'] or '?'}",
                    None,
                    pr["to_desg"],
                    pr["pro_refno"],
                    None,
                )
            )
        for rw in self.by_emp[emp]["reward"]:
            text = " - ".join(x for x in (rw["Rwardcause"], rw["RwardDecs"]) if x)
            entries.append(
                (
                    "reward",
                    rw["rwrdId"],
                    m.as_date(rw["Rwarddate"]),
                    f"Reward: {text}",
                    None,
                    None,
                    rw["RwardRefNo"],
                    f"Rewarded by {rw['RwardBy']}" if rw["RwardBy"] else None,
                )
            )
        for li in self.by_emp[emp]["lien"]:
            span = f"{li['FromDate'] or '?'} to {li['ToDate'] or 'open'}"
            entries.append(
                (
                    "lien",
                    li["LienId"],
                    m.as_date(li["FromDate"]),
                    f"Lien / deputation: {li['LienFromToOrg'] or '?'}; posting"
                    f" {li['PostingBankLien'] or '?'}; {span}",
                    li["PostingBankLien"],
                    None,
                    None,
                    f"Lien ref. date {li['LienRefDate']}" if li["LienRefDate"] else None,
                )
            )
        for table, lid, when, particulars, office, desig, order_no, remarks in entries:
            if when is None:
                self.r.add(table, lid, emp, "date", "no date; not stored")
            elif table in {"transfer", "promotion_history"} and when == start:
                self.r.loaded[f"{table}.is_present_posting"] += 1
            elif when >= start:
                self.r.add(
                    table,
                    lid,
                    emp,
                    "date",
                    f"{when} is on/after the present posting ({start}); the legacy service book"
                    f" holds only earlier entries",
                )
            else:
                self.guarded(
                    table,
                    lid,
                    emp,
                    "row",
                    "INSERT INTO hr.service_book_legacy (employee_id, event_date, particulars, office_text,"
                    " designation_text, order_no, remarks, source_page) VALUES (%s, %s, %s, %s,"
                    " %s, %s, %s, %s)",
                    (
                        eid,
                        when,
                        particulars,
                        office,
                        desig,
                        order_no,
                        remarks,
                        f"old HR system {table} #{lid}",
                    ),
                )

    # summary -----------------------------------------------------------------------------
    def unmapped(self) -> list[tuple[str, str, int, str]]:
        out = []
        for table, fields in UNMAPPED.items():
            for fld, why in fields.items():
                n = sum(1 for r in self.t[table] if r.get(fld) not in (None, "0"))
                if n:
                    out.append((table, fld, n, why))
        return out


def run(conn: psycopg.Connection[Any], dump: Path, out: Path, commit: bool, enc_key: str | None) -> Report:
    tables = read_tables(dump, TABLES)
    with conn.transaction() as tx:
        user = conn.execute("SELECT user_id FROM hr.get_login_user('superadmin')").fetchone()
        if user is None or user[0] is None:
            raise Skip("user 'superadmin' not found")
        conn.execute(
            "SELECT set_config('app.user_id', %s, true), set_config('app.client_ip', 'legacy-import', true),"
            " set_config('app.request_id', %s, true), set_config('statement_timeout', '0', true)",
            (str(user[0]), str(uuid.uuid4())),
        )
        if enc_key:
            conn.execute("SELECT set_config('app.enc_key', %s, true)", (enc_key,))
        imp = Importer(conn, tables, bool(enc_key))
        imp.load_lookups()
        imp.load_offices()
        imp.load_designations()
        imp.load_employees()
        imp.r.write(out, imp.unmapped())
        if not commit:
            raise psycopg.Rollback(tx)
    return imp.r
