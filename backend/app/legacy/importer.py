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
    "punishment",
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
        "photo": "picture files are not in the dump",
        "signature": "signature files are not in the dump",
    },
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
        self.union: dict[tuple[str, str, str], str] = {}
        by_emp: dict[str, dict[str, list[Row]]] = defaultdict(lambda: defaultdict(list))
        for t in (
            "transfer",
            "promotion_history",
            "reward",
            "lien",
            "punishment",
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
            if loc["DistrictCode"] and loc["UpazillaCode"] and loc.get("Unioncode") and loc.get("Unionname"):
                key = (loc["DistrictCode"].zfill(2), loc["UpazillaCode"].zfill(2), loc["Unioncode"].zfill(2))
                self.union[key] = loc["Unionname"]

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

    def address(
        self, p: Row, pre: str, home: Any
    ) -> tuple[str, str | None, str | None, Any, tuple[str | None, ...]] | None:
        """(line, post office, thana, district id, (village, house, road, union/ward))"""
        parts = [p[f"{pre}_house"], p[f"{pre}_vill"], p[f"{pre}_road"]]
        line = (
            ", ".join(x for x in parts if x) or p["address_present" if pre == "pre" else "address_permanent"]
        )
        if not line:
            return None
        dist = m.district_code(p[f"{pre}_dist"])
        dist_id = self.ids["geo_districts"].get(dist) if dist else None
        thana = union = None
        if p[f"{pre}_dist"] and p[f"{pre}_ps"]:
            thana = self.thana.get((p[f"{pre}_dist"].zfill(2), p[f"{pre}_ps"].zfill(2)))
            if p[f"{pre}_po"]:
                union = self.union.get(
                    (p[f"{pre}_dist"].zfill(2), p[f"{pre}_ps"].zfill(2), p[f"{pre}_po"].zfill(2))
                )
        parts5 = (p[f"{pre}_vill"], p[f"{pre}_house"], p[f"{pre}_road"], union)
        return line, p[f"{pre}_postoffice"], thana, dist_id or home, parts5

    def load_employees(self) -> None:
        existing = {r[0]: r[1] for r in self.c.execute("SELECT employee_no, id FROM hr.employees")}
        file_nos = Counter(p["PersonalFileNo"] for p in self.t["personal"] if p["PersonalFileNo"])
        taken = {r[0] for r in self.c.execute("SELECT personal_file_no FROM hr.employees")}
        for p in sorted(self.t["personal"], key=lambda r: int(r["emp_id"] or 0)):
            emp = p["emp_id"]
            if emp in existing:
                self.r.loaded["employees.already_present"] += 1
                self.supplement(p, existing[emp])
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
            mail = (mail[0], mail[1], mail[2], perm[3], mail[4])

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
                " post_office, thana_text, geo_district_id, effective_from,"
                " village, house_no, road_block, union_ward)"
                " VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)",
                (eid, kind, a[0], a[1], a[2], a[3], joining, *a[4]),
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
        self.secrets(p, eid, ("nid", "etin", "account_salary"))
        self.extras_rest(p, eid, start, emp, joining)

    def secrets(self, p: Row, eid: Any, which: tuple[str, ...]) -> None:
        """NID, E-TIN, salary account (encrypted); `which` = the ones to store."""
        emp = p["emp_id"]
        joining = m.as_date(p["date_joinbank"])
        for fld, col, ok_len in (("nid", "nid", {10, 13, 17}), ("etin", "etin", {12})):
            raw = p[col]
            if not raw or fld not in which:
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
        if p["account_salary"] and "account_salary" in which:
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

    def extras_rest(self, p: Row, eid: Any, start: date, emp: Any, joining: date | None) -> None:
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
        self.pds_details(p, eid)
        self.family(p, eid)
        self.education(emp, eid)
        self.training(emp, eid)
        self.service_book(emp, eid, start)
        self.career_records(emp, eid)

    def secret(self, table: str, legacy_id: Any, emp: Any, fld: str, raw: str | None) -> tuple[Any, Any]:
        """(encrypt expression value, last 4) for an NID / account number, or (None, None)."""
        val = m.digits(raw)
        if not raw or not val:
            return None, None
        if not self.has_key:
            self.r.add(table, legacy_id, emp, fld, "RAKUB_ENC_KEY is not set; not stored")
            return None, None
        return val, val[-4:]

    def pds_details(self, p: Row, eid: Any) -> None:
        """The PDS values that have no other place (spec 46), as the old system holds them."""
        emp = p["emp_id"]
        cash, cash4 = self.secret("personal", emp, emp, "account_security", p["account_security"])
        surety = m.poisha(p["guarantee_amount"])
        cols: dict[str, Any] = {
            "birth_place": p["birth_district"],
            "passport_no": p["passport"],
            "birth_certificate_no": p["birth_certificate"],
            "hobby": p["hobby"],
            "extra_curricular": p["extra_curri"],
            "father_mobile": p["father_contact"],
            "mother_mobile": p["mother_contact"],
            "office_mobile": p["mobile_office"],
            "office_telephone": p["telephone"],
            "office_email": p["email_office"],
            "police_verification": m.yes_no(p["policeverification"]),
            "benevolent_no": p["bvno"],
            "employment_category": p["status_employment"],
            "joining_designation_text": p["designation_join"],
            "joining_scale_text": p["joiningscale"],
            "last_promotion_date": m.as_date(p["date_promotion"]),
            "officer_promotion_date": m.as_date(p["promotionDtOfficer"]),
            "pf_type": p["pftype"],
            "pf_rate_text": p["pf_rate"],
            "present_scale_text": p["scale_present"],
            "present_basic_poisha": m.poisha(p["basicpay"]),
            "last_increment_date": m.as_date(p["increment_last"]),
            "field_experience_years": m.whole(p["field_exp"]),
            "surety_name": p["guarantee_name"],
            "surety_address": p["guarantee_address"],
            "surety_amount_poisha": surety,
            "cash_security_account_last4": cash4,
            "study_permission_authority": p["st_authority"],
            "study_permission_ref_no": p["st_ref"],
            "study_permission_date": m.as_date(p["st_date"]),
            "study_permission_course": p["st_degree"],
            "jaibb_text": p["diploma_JAIBB"],
            "jaibb_enrollment_no": p["d_enrollno_JAIBB"],
            "jaibb_roll_no": p["d_rollno_JAIBB"],
            "jaibb_year_text": p["d_year_JAIBB"],
            "jaibb_month_text": p["d_month_JAIBB"],
            "daibb_text": p["diploma_DAIBB"],
            "daibb_enrollment_no": p["d_enrollno_DAIBB"],
            "daibb_roll_no": p["d_rollno_DAIBB"],
            "daibb_year_text": p["d_year_DAIBB"],
            "daibb_month_text": p["d_month_DAIBB"],
        }
        cols = {k: v for k, v in cols.items() if v not in (None, "")}
        if p["policeverification"] and cols.get("police_verification") is None:
            self.r.add("personal", emp, emp, "policeverification", "not Yes / No; left empty")
        names = ", ".join(["employee_id", *cols])
        marks = ", ".join(["%s"] * (len(cols) + 1))
        values: list[Any] = [eid, *cols.values()]
        if cash:
            names += ", cash_security_account_enc"
            marks += ", hr.pgp_sym_encrypt(%s, current_setting('app.enc_key'))"
            values.append(cash)
        self.guarded(
            "personal",
            emp,
            emp,
            "pds_details",
            f"INSERT INTO hr.employee_pds_details ({names}) VALUES ({marks})",  # noqa: S608 - fixed names
            tuple(values),
        )

    def family(self, p: Row, eid: Any, spouses_too: bool = True, children_too: bool = True) -> None:
        emp = p["emp_id"]
        spouses = [s for s in self.by_emp[emp]["spouse"] if s["sp_name"]] if spouses_too else []
        rows = [
            (
                "spouse",
                s["spId"],
                s["sp_name"],
                s["sp_gender"],
                s["sp_father"],
                s["sp_mother"],
                s["sp_dob"],
                s["sp_relation"],
                s["sp_nid"],
                s["sp_contact"],
                s["sp_address"],
                s["sp_org"],
                s["sp_orgaddress"],
                s["sp_desi"],
            )
            for s in spouses
        ]
        if spouses_too and not rows and p["sp_name"]:  # older records kept the spouse on the personal row
            rows = [
                (
                    "personal",
                    emp,
                    p["sp_name"],
                    p["sp_gender"],
                    p["sp_father"],
                    p["sp_mother"],
                    p["sp_dob"],
                    p["sp_relation"],
                    p["sp_nid"],
                    p["sp_contact"],
                    p["sp_address"],
                    p["sp_organization"],
                    p["sp_orgPlace"],
                    p["sp_designation"],
                )
            ]
        for table, lid, name, gender, father, mother, dob, rel, nid, mob, addr, org, org_addr, desig in rows:
            enc, last4 = self.secret(table, lid, emp, "sp_nid", nid)
            relation = {"wife": "wife", "husband": "husband"}.get(m.norm(rel))
            self.guarded(
                "spouse" if table == "spouse" else "personal",
                lid,
                emp,
                "row" if table == "spouse" else "spouse",
                "INSERT INTO hr.employee_spouses (employee_id, name_en, gender, father_name, mother_name,"
                " date_of_birth, relation, nid_enc, nid_last4, mobile, address, organisation,"
                " organisation_address, designation_text) VALUES (%s, %s, %s, %s, %s, %s, %s,"
                " CASE WHEN %s::text IS NULL THEN NULL"
                " ELSE hr.pgp_sym_encrypt(%s::text, current_setting('app.enc_key')) END,"
                " %s, %s, %s, %s, %s, %s)",
                (
                    eid,
                    name,
                    m.GENDER.get(m.norm(gender)),
                    father,
                    mother,
                    m.as_date(dob),
                    relation,
                    enc,
                    enc,
                    last4,
                    mob,
                    addr,
                    org,
                    org_addr,
                    desig,
                ),
            )
        for c in self.by_emp[emp]["child"] if children_too else []:
            if not c["childName"]:
                self.r.add("child", c["chId"], emp, "row", "no child name")
                continue
            enc, last4 = self.secret("child", c["chId"], emp, "ch_nid", c["ch_nid"])
            self.guarded(
                "child",
                c["chId"],
                emp,
                "row",
                "INSERT INTO hr.employee_children (employee_id, name_en, gender, nationality,"
                " country_of_residence, nid_enc, nid_last4, birth_certificate_no, date_of_birth,"
                " is_disabled, last_qualification) VALUES (%s, %s, %s, %s, %s,"
                " CASE WHEN %s::text IS NULL THEN NULL"
                " ELSE hr.pgp_sym_encrypt(%s::text, current_setting('app.enc_key')) END,"
                " %s, %s, %s, %s, %s)",
                (
                    eid,
                    c["childName"],
                    m.GENDER.get(m.norm(c["chGender"])),
                    c["ch_nationality"],
                    c["ch_country"],
                    enc,
                    enc,
                    last4,
                    c["ch_birthcert"],
                    m.as_date(c["ch_dob"]),
                    {"yes": True, "no": False}.get(m.norm(c["ch_disable"])),
                    c["ch_quality"],
                ),
            )

    def supplement(self, p: Row, eid: Any) -> None:
        """An employee loaded by an earlier run: fill only what is still missing (spec 46):
        NID / E-TIN / salary account (when the key is set now), the PDS details, spouses,
        children, the old career rows, and the new address / education / training columns.
        Values already stored are never changed."""
        emp = p["emp_id"]
        have = self.c.execute(
            "SELECT e.nid_enc IS NOT NULL, e.etin_enc IS NOT NULL,"
            " EXISTS (SELECT 1 FROM hr.employee_bank_accounts b WHERE b.employee_id = e.id),"
            " EXISTS (SELECT 1 FROM hr.employee_pds_details d WHERE d.employee_id = e.id),"
            " EXISTS (SELECT 1 FROM hr.employee_spouses s WHERE s.employee_id = e.id),"
            " EXISTS (SELECT 1 FROM hr.employee_children c WHERE c.employee_id = e.id),"
            " EXISTS (SELECT 1 FROM hr.legacy_career_records r WHERE r.employee_id = e.id)"
            " FROM hr.employees e WHERE e.id = %s",
            (eid,),
        ).fetchone()
        if have is None:
            return
        nid, etin, bank, pds, spouse, child, career = have
        if self.has_key:
            missing = tuple(
                k for k, done in (("nid", nid), ("etin", etin), ("account_salary", bank)) if not done
            )
            self.secrets(p, eid, missing)
        if not pds:
            self.pds_details(p, eid)
        if not spouse or not child:
            self.family(p, eid, spouses_too=not spouse, children_too=not child)
        if self.has_key and (pds or spouse or child):
            self.fill_family_secrets(p, eid)
        if not career:
            self.career_records(emp, eid)
        home = None
        for kind, pre in (("permanent", "per"), ("mailing", "pre")):
            a = self.address(p, pre, home)
            if a is None or not any(a[4]):
                continue
            self.guarded(
                "personal",
                emp,
                emp,
                f"{kind}_address_parts",
                "UPDATE hr.employee_addresses SET village = %s, house_no = %s, road_block = %s,"
                " union_ward = %s WHERE employee_id = %s AND address_kind = %s AND effective_to IS NULL"
                " AND village IS NULL AND house_no IS NULL AND road_block IS NULL AND union_ward IS NULL",
                (*a[4], eid, kind),
            )
        for e in self.by_emp[emp]["education"]:
            if not (e["Session"] or e["ExamRoll"] or e["duration"]):
                continue
            level = m.exam_level(e["examName"], e["examRank"], e["duration"]) or ""
            self.guarded(
                "education",
                e["eduId"],
                emp,
                "session_roll",
                "UPDATE hr.employee_education SET duration_years = %s, session_text = %s, exam_roll = %s"
                " WHERE employee_id = %s AND exam_name = %s AND institution IS NOT DISTINCT FROM %s"
                " AND duration_years IS NULL AND session_text IS NULL AND exam_roll IS NULL",
                (
                    m.whole(e["duration"], 1, 20),
                    e["Session"],
                    e["ExamRoll"],
                    eid,
                    e["examName"] or level.upper(),
                    e["InsName"],
                ),
            )
        for t in self.by_emp[emp]["training"]:
            title = t["trainingName"] or t["title"]
            sub = t["title"] if t["trainingName"] else None
            if not title or not (sub or t["evaluation"]):
                continue
            self.guarded(
                "training",
                t["trid"],
                emp,
                "title_evaluation",
                "UPDATE hr.employee_external_trainings SET title_text = %s, evaluation_text = %s"
                " WHERE employee_id = %s AND course_title = %s AND institute_text IS NOT DISTINCT FROM %s"
                " AND title_text IS NULL AND evaluation_text IS NULL",
                (sub, t["evaluation"], eid, title, t["placeTraining"]),
            )

    def fill_family_secrets(self, p: Row, eid: Any) -> None:
        """Rows stored by a run without RAKUB_ENC_KEY: add the encrypted numbers now."""
        emp = p["emp_id"]
        enc = "hr.pgp_sym_encrypt(%s::text, current_setting('app.enc_key'))"
        cash, cash4 = self.secret("personal", emp, emp, "account_security", p["account_security"])
        if cash:
            self.guarded(
                "personal",
                emp,
                emp,
                "account_security",
                f"UPDATE hr.employee_pds_details SET cash_security_account_enc = {enc},"  # noqa: S608
                " cash_security_account_last4 = %s WHERE employee_id = %s"
                " AND cash_security_account_enc IS NULL",
                (cash, cash4, eid),
            )
        spouses = [(s["spId"], s["sp_name"], s["sp_nid"]) for s in self.by_emp[emp]["spouse"] if s["sp_name"]]
        for lid, name, raw in spouses or [(emp, p["sp_name"], p["sp_nid"])]:
            val, last4 = self.secret("spouse", lid, emp, "sp_nid", raw)
            if val and name:
                self.guarded(
                    "spouse",
                    lid,
                    emp,
                    "sp_nid",
                    f"UPDATE hr.employee_spouses SET nid_enc = {enc}, nid_last4 = %s"  # noqa: S608
                    " WHERE employee_id = %s AND name_en = %s AND nid_enc IS NULL",
                    (val, last4, eid, name),
                )
        for c in self.by_emp[emp]["child"]:
            val, last4 = self.secret("child", c["chId"], emp, "ch_nid", c["ch_nid"])
            if val and c["childName"]:
                self.guarded(
                    "child",
                    c["chId"],
                    emp,
                    "ch_nid",
                    f"UPDATE hr.employee_children SET nid_enc = {enc}, nid_last4 = %s"  # noqa: S608
                    " WHERE employee_id = %s AND name_en = %s AND nid_enc IS NULL",
                    (val, last4, eid, c["childName"]),
                )

    def career_records(self, emp: str, eid: Any) -> None:
        """Every old transfer / promotion / reward / punishment / lien row as recorded (the
        PDS history tables), whatever its date."""
        rows: list[tuple[Any, ...]] = []
        for t in self.by_emp[emp]["transfer"]:
            rows.append(
                (
                    "transfer",
                    t["transfer_from"],
                    t["transfer_to"],
                    t["designation_transfer"],
                    m.as_date(t["date_jointransfer"]) or m.as_date(t["date_release"]),
                    m.as_date(t["date_release"]),
                    t["release_refno"],
                    m.as_date(t["date_jointransfer"]),
                    t["join_refno"],
                    None,
                    None,
                    None,
                    None,
                    "transfer",
                    t["trnsId"],
                )
            )
        for pr in self.by_emp[emp]["promotion_history"]:
            rows.append(
                (
                    "promotion",
                    pr["from_desg"],
                    pr["to_desg"],
                    None,
                    m.as_date(pr["promotion_date"]),
                    None,
                    None,
                    None,
                    pr["pro_refno"],
                    None,
                    None,
                    None,
                    None,
                    "promotion_history",
                    pr["promotion_id"],
                )
            )
        for rw in self.by_emp[emp]["reward"]:
            rows.append(
                (
                    "reward",
                    None,
                    None,
                    None,
                    m.as_date(rw["Rwarddate"]),
                    None,
                    None,
                    None,
                    rw["RwardRefNo"],
                    None,
                    rw["RwardBy"],
                    rw["Rwardcause"],
                    rw["RwardDecs"],
                    "reward",
                    rw["rwrdId"],
                )
            )
        for pu in self.by_emp[emp]["punishment"]:
            rows.append(
                (
                    "punishment",
                    None,
                    None,
                    None,
                    m.as_date(pu["p_date"]),
                    None,
                    None,
                    None,
                    pu["p_refno"],
                    m.as_date(pu["p_date"]),
                    pu["p_refauth"],
                    pu["p_cause"],
                    pu["p_description"],
                    "punishment",
                    pu["pnshiId"],
                )
            )
        for li in self.by_emp[emp]["lien"]:
            rows.append(
                (
                    # lien: event_date = from date, joining_date = to date, ref_date = lien ref. date
                    "lien",
                    li["LienFromToOrg"],
                    li["PostingBankLien"],
                    None,
                    m.as_date(li["FromDate"]),
                    None,
                    None,
                    m.as_date(li["ToDate"]),
                    None,
                    m.as_date(li["LienRefDate"]),
                    None,
                    None,
                    None,
                    "lien",
                    li["LienId"],
                )
            )
        for r in rows:
            self.guarded(
                r[13],
                r[14],
                emp,
                "as_recorded",
                "INSERT INTO hr.legacy_career_records (employee_id, record_kind, from_text, to_text,"
                " as_text, event_date, release_date, release_ref_no, joining_date, ref_no, ref_date,"
                " authority_text, cause_text, description, legacy_table, legacy_id)"
                " VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)",
                (eid, *r[:13], r[13], str(r[14])),
            )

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
                " gpa_scale_x100, duration_years, session_text, exam_roll)"
                " VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)",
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
                    m.whole(e["duration"], 1, 20),
                    e["Session"],
                    e["ExamRoll"],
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
                " from_date, to_date, duration_value, duration_unit, duration_text, remarks,"
                " title_text, evaluation_text)"
                " VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)",
                (
                    eid,
                    title,
                    t["placeTraining"],
                    f,
                    to,
                    days,
                    "days" if days else None,
                    dur,
                    t["evaluation"],
                    t["title"] if t["trainingName"] else None,
                    t["evaluation"],
                ),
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


def run(
    conn: psycopg.Connection[Any],
    dump: Path,
    out: Path,
    commit: bool,
    enc_key: str | None,
    user_id: str | None = None,
    client_ip: str = "legacy-import",
) -> Report:
    """user_id: the person recorded in the audit log (default: 'superadmin', for the CLI)."""
    tables = read_tables(dump, TABLES)
    with conn.transaction() as tx:
        if user_id is None:
            user = conn.execute("SELECT user_id FROM hr.get_login_user('superadmin')").fetchone()
            if user is None or user[0] is None:
                raise Skip("user 'superadmin' not found")
            user_id = str(user[0])
        conn.execute(
            "SELECT set_config('app.user_id', %s, true), set_config('app.client_ip', %s, true),"
            " set_config('app.request_id', %s, true), set_config('statement_timeout', '0', true)",
            (user_id, client_ip, str(uuid.uuid4())),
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
