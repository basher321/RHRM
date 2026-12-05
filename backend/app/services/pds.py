"""Personal Data Sheet of one employee (spec 46): every field of the old system's PDS.

The core record comes from employees.record() (field rules applied). The rest is read from
the PDS tables of migration 045 and the employee's background tables. Encrypted numbers
(NID, E-TIN, salary account, spouse / child NID, cash security account) are revealed only
when the server's key is set for the transaction and the database allows it (each reveal is
logged); otherwise the last 4 digits are given as '****1234'.
"""

from typing import Any, LiteralString

import psycopg
from psycopg import AsyncConnection, sql

from app.db import fetch_all, fetch_one, fetch_val
from app.services import employees

_DETAILS: LiteralString = (
    "SELECT d.*, NULL::bytea AS cash_security_account_enc"
    " FROM hr.employee_pds_details d WHERE d.employee_id = %s"
)
_ADDRESSES: LiteralString = (
    "SELECT a.address_kind, a.line_en, a.village, a.house_no, a.road_block, a.union_ward,"
    " a.post_office, coalesce(t.name_en, a.thana_text) AS thana, d.name_en AS district,"
    " v.name_en AS division"
    " FROM hr.employee_addresses a"
    " LEFT JOIN hr.geo_thanas t ON t.id = a.geo_thana_id"
    " LEFT JOIN hr.geo_districts d ON d.id = a.geo_district_id"
    " LEFT JOIN hr.geo_divisions v ON v.id = d.geo_division_id"
    " WHERE a.employee_id = %s AND a.effective_to IS NULL"
)
_SPOUSES: LiteralString = (
    "SELECT id, name_en, gender, father_name, mother_name, date_of_birth, relation, nid_last4,"
    " mobile, address, organisation, organisation_address, designation_text"
    " FROM hr.employee_spouses WHERE employee_id = %s ORDER BY created_at, name_en"
)
_CHILDREN: LiteralString = (
    "SELECT id, name_en, gender, nationality, country_of_residence, nid_last4,"
    " birth_certificate_no, date_of_birth, is_disabled, last_qualification"
    " FROM hr.employee_children WHERE employee_id = %s ORDER BY date_of_birth NULLS LAST, name_en"
)
_EDUCATION: LiteralString = (
    "SELECT e.exam_name, e.group_subject, coalesce(b.name_en, e.university_name) AS board_university,"
    " e.institution, e.duration_years, e.result_type, e.result_text, e.gpa_x100, e.gpa_scale_x100,"
    " e.passing_year, e.session_text, e.exam_roll"
    " FROM hr.employee_education e"
    " LEFT JOIN hr.education_boards b ON b.id = e.board_id"
    " LEFT JOIN hr.exam_levels l ON l.id = e.exam_level_id"
    " WHERE e.employee_id = %s ORDER BY e.passing_year NULLS LAST, l.sort_order NULLS LAST"
)
_TRAININGS: LiteralString = (
    "SELECT course_title, title_text, from_date, to_date, institute_text, duration_value,"
    " duration_text, coalesce(evaluation_text, remarks) AS evaluation"
    " FROM hr.employee_external_trainings WHERE employee_id = %s ORDER BY from_date DESC NULLS LAST"
)
_DIPLOMAS: LiteralString = (
    "SELECT exam, part, passed_month FROM hr.employee_banking_diplomas WHERE employee_id = %s"
)
_CAREER: LiteralString = (
    "SELECT record_kind, from_text, to_text, as_text, event_date, release_date, release_ref_no,"
    " joining_date, ref_no, ref_date, authority_text, cause_text, description"
    " FROM hr.legacy_career_records WHERE employee_id = %s"
    " ORDER BY event_date DESC NULLS LAST, legacy_id"
)
_PF: LiteralString = (
    "SELECT alphabet, index_no FROM hr.pf_accounts WHERE employee_id = %s"
    " ORDER BY opened_on DESC NULLS LAST LIMIT 1"
)
_BANK: LiteralString = (
    "SELECT id, account_last4 FROM hr.employee_bank_accounts WHERE employee_id = %s"
    " ORDER BY effective_to IS NULL DESC, effective_from DESC LIMIT 1"
)
_DEPARTMENT: LiteralString = (
    "SELECT d.name_en FROM hr.employees e JOIN hr.departments d ON d.id = e.current_department_id"
    " WHERE e.id = %s"
)
_PRESENT_SINCE: LiteralString = (
    "SELECT max(effective_from) FROM hr.employee_postings p"
    " WHERE p.employee_id = %s AND (p.effective_to IS NULL OR p.effective_to > current_date)"
    "   AND p.source <> 'promotion'"
)


def _masked(last4: Any) -> str | None:
    return f"****{last4}" if last4 else None


async def _reveal(conn: AsyncConnection[Any], query: LiteralString, params: tuple[Any, ...]) -> str | None:
    """The clear value, or None when the database refuses (no key, field hidden)."""
    try:
        async with conn.transaction():  # a refusal must not end the request's transaction
            value = await fetch_val(conn, query, params)
    except psycopg.Error:
        return None
    return str(value) if value is not None else None


async def pds(conn: AsyncConnection[Any], employee_id: Any, key_set: bool) -> dict[str, Any]:
    rec = await employees.record(conn, employee_id)
    details = await fetch_one(conn, _DETAILS, (employee_id,)) or {}
    details.pop("cash_security_account_enc", None)
    spouses = await fetch_all(conn, _SPOUSES, (employee_id,))
    children = await fetch_all(conn, _CHILDREN, (employee_id,))
    bank = await fetch_one(conn, _BANK, (employee_id,))
    pf = await fetch_one(conn, _PF, (employee_id,))

    nid = _masked(rec.get("nid_last4"))
    etin = _masked(rec.get("etin_last4"))
    salary = _masked(bank["account_last4"]) if bank else None
    cash = _masked(details.get("cash_security_account_last4"))
    if key_set:
        if "nid_last4" in rec and rec.get("nid_last4"):
            nid = await _reveal(conn, "SELECT hr.reveal_employee_secret(%s, 'nid')", (employee_id,)) or nid
        if "etin_last4" in rec and rec.get("etin_last4"):
            etin = await _reveal(conn, "SELECT hr.reveal_employee_secret(%s, 'etin')", (employee_id,)) or etin
        if bank:
            salary = (
                await _reveal(conn, "SELECT hr.reveal_pds_secret('salary_account', %s)", (bank["id"],))
                or salary
            )
        if details.get("cash_security_account_last4"):
            cash = (
                await _reveal(conn, "SELECT hr.reveal_pds_secret('cash_security', %s)", (details["id"],))
                or cash
            )
    for s in spouses:
        s["nid"] = _masked(s.pop("nid_last4"))
        if key_set and s["nid"]:
            s["nid"] = (
                await _reveal(conn, "SELECT hr.reveal_pds_secret('spouse_nid', %s)", (s["id"],)) or s["nid"]
            )
    for c in children:
        c["nid"] = _masked(c.pop("nid_last4"))
        if key_set and c["nid"]:
            c["nid"] = (
                await _reveal(conn, "SELECT hr.reveal_pds_secret('child_nid', %s)", (c["id"],)) or c["nid"]
            )

    addresses = {a["address_kind"]: a for a in await fetch_all(conn, _ADDRESSES, (employee_id,))}
    career: dict[str, list[dict[str, Any]]] = {
        k: [] for k in ("transfer", "promotion", "reward", "punishment", "lien")
    }
    for r in await fetch_all(conn, _CAREER, (employee_id,)):
        career[r.pop("record_kind")].append(r)

    return {
        "employee": rec,
        "department": await fetch_val(conn, _DEPARTMENT, (employee_id,)),
        "present_place_since": await fetch_val(conn, _PRESENT_SINCE, (employee_id,)),
        "details": details,
        "secrets": {"nid": nid, "etin": etin, "salary_account": salary, "cash_security_account": cash},
        "pf_number": f"{pf['alphabet']}-{pf['index_no']}" if pf and pf["index_no"] else None,
        "addresses": {"permanent": addresses.get("permanent"), "present": addresses.get("mailing")},
        "spouses": spouses,
        "children": children,
        "education": await fetch_all(conn, _EDUCATION, (employee_id,)),
        "trainings": await fetch_all(conn, _TRAININGS, (employee_id,)),
        "banking_diplomas": await fetch_all(conn, _DIPLOMAS, (employee_id,)),
        "career": career,
    }


# Entry (spec 47) ------------------------------------------------------------------------

_DETAILS_ROW: LiteralString = "SELECT * FROM hr.employee_pds_details WHERE employee_id = %s"


async def details(conn: AsyncConnection[Any], employee_id: Any) -> dict[str, Any]:
    """The PDS details of one employee ({} when none yet); never the encrypted column."""
    await employees.ensure_visible(conn, employee_id)
    row = await fetch_one(conn, _DETAILS_ROW, (employee_id,))
    if row is None:
        return {}
    return {k: v for k, v in row.items() if not k.endswith("_enc")}


async def save_details(
    conn: AsyncConnection[Any], employee_id: Any, values: dict[str, Any]
) -> dict[str, Any]:
    """Writes the fields sent. The row is updated when it exists (needs edit) and added
    the first time (needs create), as row-level security allows."""
    await employees.ensure_visible(conn, employee_id)
    if values:
        names = list(values)
        update = sql.SQL("UPDATE hr.employee_pds_details SET {sets} WHERE employee_id = %s").format(
            sets=sql.SQL(", ").join(sql.SQL("{} = %s").format(sql.Identifier(n)) for n in names)
        )
        async with conn.cursor() as cur:
            await cur.execute(update, [*(values[n] for n in names), employee_id])
            found = cur.rowcount
        if not found:
            insert = sql.SQL(
                "INSERT INTO hr.employee_pds_details (employee_id, {cols}) VALUES (%s, {vals})"
            ).format(
                cols=sql.SQL(", ").join(sql.Identifier(n) for n in names),
                vals=sql.SQL(", ").join(sql.Placeholder() for _ in names),
            )
            await conn.execute(insert, [employee_id, *(values[n] for n in names)])
    return await details(conn, employee_id)


async def set_cash_security(conn: AsyncConnection[Any], employee_id: Any, value: str) -> dict[str, Any]:
    """Stores the cash security account encrypted (needs app.enc_key); returns the last 4."""
    await employees.ensure_visible(conn, employee_id)
    row_id = await fetch_val(
        conn, "SELECT id FROM hr.employee_pds_details WHERE employee_id = %s", (employee_id,)
    )
    if row_id is None:
        row_id = await fetch_val(
            conn, "INSERT INTO hr.employee_pds_details (employee_id) VALUES (%s) RETURNING id", (employee_id,)
        )
    last4 = await fetch_val(conn, "SELECT hr.set_pds_secret('cash_security', %s, %s)", (row_id, value))
    return {"cash_security_account_last4": last4}
