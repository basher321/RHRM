"""The employee record (spec 33 B, C, F, G).

Reads run under the caller's row-level security: an employee the caller cannot see
gives 404. The full record is one SQL statement (core row + current name, addresses,
posting, status, class and quotas as JSON) plus one query for the field rules.
The encrypted columns nid_enc / etin_enc are never selected.
"""

import uuid
from typing import Any, LiteralString

import psycopg
from psycopg import AsyncConnection, sql
from psycopg.types.json import Jsonb
from starlette.datastructures import QueryParams

from app.db import fetch_all, fetch_one, fetch_val
from app.errors import AppError
from app.fields import FieldRules, load_rules
from app.listing import F, ListSpec, run_list, subquery
from app.schemas.employees import AddressChange, AddressIn, EmployeeCreate, NameChange, QuotaIn
from app.updating import apply_update, with_version

RESOURCE = "employee_records"

# Core fields of the record that field rules apply to (field_meta covers these).
CORE_FIELDS = (
    "employee_no",
    "personal_file_no",
    "file_post_code",
    "date_of_birth",
    "dob_source",
    "dob_as_per_nid",
    "gender",
    "religion_id",
    "blood_group",
    "marital_status",
    "marriage_date",
    "home_district_id",
    "nationality",
    "nid_last4",
    "etin_last4",
    "email",
    "mobile",
    "emergency_mobile",
    "languages",
    "joining_date",
    "appointed_office_id",
    "confirmation_date",
    "prl_start_date",
    "retirement_date",
    "photo_document_id",
    "signature_document_id",
)
# Display fields that disappear together with a hidden field.
COMPANIONS = {
    "religion_id": ("religion_name_en",),
    "home_district_id": ("home_district_name_en",),
    "appointed_office_id": ("appointed_office_name_en",),
}
CREATE_FIELDS = (
    "employee_no",
    "file_post_code",
    "date_of_birth",
    "dob_source",
    "dob_as_per_nid",
    "gender",
    "religion_id",
    "blood_group",
    "marital_status",
    "marriage_date",
    "home_district_id",
    "nationality",
    "email",
    "mobile",
    "emergency_mobile",
    "languages",
    "joining_date",
    "appointed_office_id",
    "confirmation_date",
)
CORE_EDITABLE = frozenset(CREATE_FIELDS) - {"employee_no", "file_post_code"}

# List -----------------------------------------------------------------------------------

_LIST_COLUMNS = {
    # API field -> column of the list source; the 'hideable' ones follow field rules.
    "id": "id",
    "employee_no": "employee_no",
    "personal_file_no": "personal_file_no",
    "name_en": "name_en",
    "name_bn": "name_bn",
    "current_designation_id": "current_designation_id",
    "designation_short_name": "designation_short_name",
    "current_post_id": "current_post_id",
    "post_name_en": "post_name_en",
    "current_office_id": "current_office_id",
    "office_name_en": "office_name_en",
    "current_status_id": "current_status_id",
    "status_name_en": "status_name_en",
    "current_class_id": "current_class_id",
    "class_name_en": "class_name_en",
    "joining_date": "joining_date",
    "prl_start_date": "prl_start_date",
    "is_sample": "is_sample",
    "gender": "gender",
    "blood_group": "blood_group",
    "home_district_id": "home_district_id",
    "date_of_birth": "date_of_birth",
    "nid_last4": "nid_last4",
    "updated_at": "updated_at",
}
_LIST_FIELDS = {
    "office": F("current_office_id", "uuid"),
    "designation": F("current_designation_id", "uuid"),
    "post": F("current_post_id", "uuid"),
    "status": F("current_status_id", "uuid"),
    "class": F("current_class_id", "uuid"),
    "gender": F("gender", "text"),
    "blood_group": F("blood_group", "text"),
    "home_district": F("home_district_id", "uuid"),
    "joining_date": F("joining_date", "date", sortable=True),
    "date_of_birth": F("date_of_birth", "date", sortable=True),
    "prl_start_date": F("prl_start_date", "date", sortable=True),
    "is_sample": F("is_sample", "bool"),
    "employee_no": F("employee_no", "text", sortable=True),
    "personal_file_no": F("personal_file_no", "text", sortable=True),
    "name": F("name_en", "text", sortable=True),
    "nid_last4": F("nid_last4", "text"),
}
# Filter fields governed by a core field's rule.
_LIST_FIELD_RULE = {
    "gender": "gender",
    "blood_group": "blood_group",
    "home_district": "home_district_id",
    "date_of_birth": "date_of_birth",
    "nid_last4": "nid_last4",
    "joining_date": "joining_date",
    "prl_start_date": "prl_start_date",
}
# v_employee_list (security_invoker) joined to the core row for the extra filters;
# division_name_en is left out so its per-row office lookup is not run.
_LIST_SOURCE = subquery(
    sql.SQL(
        "SELECT l.employee_id AS id, l.employee_no, l.personal_file_no, l.name_en, l.name_bn,"
        " l.current_designation_id, l.designation_short_name, l.current_post_id, l.post_name_en,"
        " l.current_office_id, l.office_name_en, l.current_status_id, l.status_name_en,"
        " l.current_class_id, l.class_name_en, l.joining_date, l.prl_start_date, l.is_sample,"
        " e.gender, e.blood_group, e.home_district_id, e.date_of_birth, e.nid_last4, e.updated_at"
        " FROM hr.v_employee_list l JOIN hr.employees e ON e.id = l.employee_id"
    )
)
OFFICE_TREE_PARAM = "f.office_tree.eq"


def _list_spec(rules: FieldRules) -> ListSpec:
    """The list for this user: fields hidden by their field rules are neither returned,
    searched nor filterable (so a search cannot reveal them)."""
    hidden_columns = {
        c
        for c in (
            "gender",
            "blood_group",
            "home_district_id",
            "date_of_birth",
            "nid_last4",
            "joining_date",
            "prl_start_date",
        )
        if rules.hidden(c)
    }
    fields = {
        name: spec
        for name, spec in _LIST_FIELDS.items()
        if not (name in _LIST_FIELD_RULE and _LIST_FIELD_RULE[name] in hidden_columns)
    }
    text_columns = tuple(
        c
        for c in ("name_en", "name_bn", "employee_no", "personal_file_no", "nid_last4")
        if c not in hidden_columns
    )
    columns = tuple(c for c in _LIST_COLUMNS.values() if c not in hidden_columns)
    return ListSpec(
        source=_LIST_SOURCE,
        fields=fields,
        text_columns=text_columns,
        default_sort="name",
        columns=columns,
    )


async def list_employees(conn: AsyncConnection[Any], params: QueryParams) -> dict[str, Any]:
    """Step 32 list pattern. f.office_tree.eq=<office id> means that office and every
    office below it."""
    rules = await load_rules(conn, RESOURCE)
    base_where = None
    rest = [(k, v) for k, v in params.multi_items() if k != OFFICE_TREE_PARAM]
    tree = params.get(OFFICE_TREE_PARAM)
    if tree is not None:
        try:
            office_id = uuid.UUID(tree)
        except ValueError:
            raise AppError(
                422, "invalid_filter", "f.office_tree.eq must be an office id.", {"field": "office_tree"}
            ) from None
        base_where = (
            sql.SQL("current_office_id IN (SELECT d FROM hr.office_descendants(%s) AS d)"),
            [office_id],
        )
    return await run_list(conn, _list_spec(rules), QueryParams(rest), base_where)


# Full record ------------------------------------------------------------------------------

_RECORD: LiteralString = """
SELECT e.id, e.employee_no, e.personal_file_no, e.file_post_code, e.date_of_birth, e.dob_source,
       e.dob_as_per_nid, e.gender, e.religion_id, rl.name_en AS religion_name_en, e.blood_group,
       e.marital_status, e.marriage_date, e.home_district_id, hd.name_en AS home_district_name_en,
       e.nationality, e.nid_last4, e.etin_last4, e.email, e.mobile, e.emergency_mobile, e.languages,
       e.joining_date, e.appointed_office_id, ao.name_en AS appointed_office_name_en,
       e.confirmation_date, e.prl_start_date, e.retirement_date, e.photo_document_id,
       e.signature_document_id, e.is_sample, e.created_at, e.updated_at,
       (SELECT to_jsonb(n) - 'employee_id'
          FROM hr.employee_names n
         WHERE n.employee_id = e.id AND n.effective_from <= current_date
           AND (n.effective_to IS NULL OR current_date < n.effective_to)) AS name,
       (SELECT jsonb_object_agg(a.address_kind,
                 (to_jsonb(a) - 'employee_id')
                 || jsonb_build_object('district_name_en', d.name_en, 'thana_name_en', t.name_en))
          FROM hr.employee_addresses a
          JOIN hr.geo_districts d ON d.id = a.geo_district_id
          LEFT JOIN hr.geo_thanas t ON t.id = a.geo_thana_id
         WHERE a.employee_id = e.id AND a.effective_from <= current_date
           AND (a.effective_to IS NULL OR current_date < a.effective_to)) AS addresses,
       (SELECT jsonb_build_object(
                 'id', p.id, 'office_id', p.office_id, 'office_name_en', o.name_en,
                 'department_id', p.department_id, 'department_name_en', dp.name_en,
                 'designation_id', p.designation_id, 'designation_short_name', dg.short_name,
                 'designation_name_en', dg.name_en, 'grade_no', dg.default_grade_no,
                 'post_id', p.post_id, 'post_name_en', po.name_en,
                 'appointment_nature', p.appointment_nature, 'charge_of_post_id', p.charge_of_post_id,
                 'source', p.source, 'order_no', p.order_no, 'effective_from', p.effective_from)
          FROM hr.employee_postings p
          JOIN hr.offices o       ON o.id = p.office_id
          LEFT JOIN hr.departments dp ON dp.id = p.department_id
          JOIN hr.designations dg ON dg.id = p.designation_id
          JOIN hr.posts po        ON po.id = p.post_id
         WHERE p.employee_id = e.id AND p.effective_from <= current_date
           AND (p.effective_to IS NULL OR current_date < p.effective_to)) AS posting,
       (SELECT jsonb_build_object('id', s.id, 'code', s.status_code, 'name_en', s.name_en,
                                  'name_bn', s.name_bn, 'kind', s.status_kind)
          FROM hr.employment_statuses s WHERE s.id = e.current_status_id) AS status,
       (SELECT jsonb_build_object('id', c.id, 'code', c.class_code, 'name_en', c.name_en,
                                  'name_bn', c.name_bn, 'is_regular', c.is_regular)
          FROM hr.employee_classes c WHERE c.id = e.current_class_id) AS class,
       (SELECT coalesce(jsonb_agg(jsonb_build_object(
                 'id', q.id, 'quota_type_id', q.quota_type_id, 'code', qt.quota_code,
                 'name_en', qt.name_en, 'certificate_no', q.certificate_no) ORDER BY qt.sort_order), '[]')
          FROM hr.employee_quotas q JOIN hr.quota_types qt ON qt.id = q.quota_type_id
         WHERE q.employee_id = e.id) AS quotas
  FROM hr.employees e
  LEFT JOIN hr.religions rl     ON rl.id = e.religion_id
  LEFT JOIN hr.geo_districts hd ON hd.id = e.home_district_id
  LEFT JOIN hr.offices ao       ON ao.id = e.appointed_office_id
 WHERE e.id = %s
"""
_VISIBLE: LiteralString = "SELECT EXISTS (SELECT 1 FROM hr.employees WHERE id = %s)"


async def ensure_visible(conn: AsyncConnection[Any], employee_id: Any) -> None:
    if not await fetch_val(conn, _VISIBLE, (employee_id,)):
        raise AppError(404, "not_found", "The employee was not found.")


async def record(conn: AsyncConnection[Any], employee_id: Any) -> dict[str, Any]:
    """The full record with field rules applied (hidden fields removed, field_meta added)."""
    row = await fetch_one(conn, _RECORD, (employee_id,))
    if row is None:
        raise AppError(404, "not_found", "The employee was not found.")
    rules = await load_rules(conn, RESOURCE)
    return rules.apply(with_version(row), CORE_FIELDS, COMPANIONS)


# Create and edit --------------------------------------------------------------------------

_INSERT_NAME: LiteralString = (
    "INSERT INTO hr.employee_names (employee_id, name_en, name_bn, first_name_en, middle_name_en,"
    " last_name_en, father_name_en, father_name_bn, mother_name_en, mother_name_bn, spouse_name_en,"
    " spouse_name_bn, effective_from) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)"
)
_INSERT_ADDRESS: LiteralString = (
    "INSERT INTO hr.employee_addresses (employee_id, address_kind, line_en, line_bn, post_office,"
    " post_code, geo_thana_id, thana_text, geo_district_id, village, house_no, road_block, union_ward,"
    " effective_from) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)"
)


async def fill_defaults(conn: AsyncConnection[Any], body: EmployeeCreate) -> EmployeeCreate:
    """Values the design's Employee Register form does not ask for: the Employee ID is
    assigned on save (sequence 'employee_no'), the file post code is the parameter
    'default_file_post_code', the date of birth is as per SSC, and an address without a
    district is in the home district."""
    update: dict[str, Any] = {}
    if body.employee_no is None:
        update["employee_no"] = await fetch_val(conn, "SELECT hr.next_number('employee_no')")
    if body.file_post_code is None:
        update["file_post_code"] = await fetch_val(conn, "SELECT hr.param('default_file_post_code')")
    if body.dob_source is None:
        update["dob_source"] = "ssc"
    for kind in ("permanent_address", "mailing_address", "other_address"):
        address = getattr(body, kind)
        if address is not None and address.geo_district_id is None:
            if body.home_district_id is None:
                raise AppError(
                    422,
                    "invalid_input",
                    "Choose the Home District: it is the district of the addresses.",
                    {"fields": ["home_district_id"]},
                )
            update[kind] = address.model_copy(update={"geo_district_id": body.home_district_id})
    return body.model_copy(update=update) if update else body


async def create(conn: AsyncConnection[Any], body: EmployeeCreate) -> dict[str, Any]:
    """Core row, first name row, permanent and mailing addresses: one transaction (the
    request's). Field rules are checked by the caller (check_create)."""
    values = body.model_dump(include=set(CREATE_FIELDS), exclude_none=True)
    names = list(values)
    query = sql.SQL("INSERT INTO hr.employees ({cols}) VALUES ({vals}) RETURNING id").format(
        cols=sql.SQL(", ").join(sql.Identifier(n) for n in names),
        vals=sql.SQL(", ").join(sql.Placeholder() for _ in names),
    )
    async with conn.cursor() as cur:
        await cur.execute(query, [values[n] for n in names])
        found = await cur.fetchone()
    assert found is not None  # noqa: S101 - INSERT ... RETURNING
    employee_id = found[0]

    n = body.name
    await conn.execute(
        _INSERT_NAME,
        (
            employee_id,
            n.name_en,
            n.name_bn,
            n.first_name_en,
            n.middle_name_en,
            n.last_name_en,
            n.father_name_en,
            n.father_name_bn,
            n.mother_name_en,
            n.mother_name_bn,
            n.spouse_name_en,
            n.spouse_name_bn,
            n.effective_from or body.date_of_birth,
        ),
    )
    for kind, address in (
        ("permanent", body.permanent_address),
        ("mailing", body.mailing_address),
        ("other", body.other_address),
    ):
        if address is not None:
            start = address.effective_from or body.joining_date
            await _insert_address(conn, employee_id, kind, address, start)
    return await record(conn, employee_id)


async def _insert_address(
    conn: AsyncConnection[Any], employee_id: Any, kind: str, a: AddressIn, effective_from: Any
) -> None:
    await conn.execute(
        _INSERT_ADDRESS,
        (
            employee_id,
            kind,
            a.line_en,
            a.line_bn,
            a.post_office,
            a.post_code,
            a.geo_thana_id,
            a.thana_text,
            a.geo_district_id,
            a.village,
            a.house_no,
            a.road_block,
            a.union_ward,
            effective_from,
        ),
    )


def check_create(rules: FieldRules, body: EmployeeCreate) -> None:
    sent = body.model_dump(include=set(CREATE_FIELDS), exclude_none=True)
    rules.check_editable(sent)
    rules.check_required(sent, CREATE_FIELDS)


async def update(
    conn: AsyncConnection[Any], employee_id: uuid.UUID, version: str, changes: dict[str, Any]
) -> dict[str, Any]:
    """Field rules first (403 'field_not_editable'), then the version check (409)."""
    rules = await load_rules(conn, RESOURCE)
    rules.check_editable(changes)
    await apply_update(conn, ("hr", "employees"), employee_id, version, changes, CORE_EDITABLE)
    return await record(conn, employee_id)  # never the raw row: it holds the encrypted columns


async def change_name(conn: AsyncConnection[Any], employee_id: uuid.UUID, body: NameChange) -> list[dict]:
    row = body.model_dump(mode="json", exclude_unset=True, exclude={"effective_from"})
    await ensure_visible(conn, employee_id)
    await conn.execute(
        "SELECT hr.change_employee_name(%s, %s, %s)", (employee_id, body.effective_from, Jsonb(row))
    )
    return await names(conn, employee_id)


async def change_address(
    conn: AsyncConnection[Any], employee_id: uuid.UUID, body: AddressChange
) -> list[dict]:
    row = body.model_dump(mode="json", exclude_unset=True, exclude={"kind", "effective_from"})
    await ensure_visible(conn, employee_id)
    await conn.execute(
        "SELECT hr.change_employee_address(%s, %s, %s, %s)",
        (employee_id, body.kind, body.effective_from, Jsonb(row)),
    )
    return await addresses(conn, employee_id)


# Histories (plain arrays; newest first for names / addresses, date order for the rest) ----

_NAMES: LiteralString = "SELECT * FROM hr.employee_names WHERE employee_id = %s ORDER BY effective_from DESC"
_ADDRESSES: LiteralString = (
    "SELECT a.*, d.name_en AS district_name_en, t.name_en AS thana_name_en"
    " FROM hr.employee_addresses a JOIN hr.geo_districts d ON d.id = a.geo_district_id"
    " LEFT JOIN hr.geo_thanas t ON t.id = a.geo_thana_id"
    " WHERE a.employee_id = %s ORDER BY a.address_kind, a.effective_from DESC"
)
_POSTINGS: LiteralString = (
    "SELECT p.*, o.name_en AS office_name_en, dp.name_en AS department_name_en,"
    " dg.short_name AS designation_short_name, dg.default_grade_no AS grade_no, po.name_en AS post_name_en"
    " FROM hr.employee_postings p JOIN hr.offices o ON o.id = p.office_id"
    " LEFT JOIN hr.departments dp ON dp.id = p.department_id"
    " JOIN hr.designations dg ON dg.id = p.designation_id JOIN hr.posts po ON po.id = p.post_id"
    " WHERE p.employee_id = %s ORDER BY p.effective_from"
)
_STATUS_HISTORY: LiteralString = (
    "SELECT h.*, s.status_code, s.name_en AS status_name_en FROM hr.employee_status_history h"
    " JOIN hr.employment_statuses s ON s.id = h.status_id WHERE h.employee_id = %s ORDER BY h.effective_from"
)
_CLASS_HISTORY: LiteralString = (
    "SELECT h.*, c.class_code, c.name_en AS class_name_en FROM hr.employee_class_history h"
    " JOIN hr.employee_classes c ON c.id = h.class_id WHERE h.employee_id = %s ORDER BY h.effective_from"
)
_SERVICE_BOOK: LiteralString = "SELECT * FROM hr.service_book(%s)"
_PAY_HISTORY: LiteralString = (
    "SELECT * FROM hr.v_pay_fixation_sheet WHERE employee_id = %s ORDER BY effective_from"
)


async def _history(
    conn: AsyncConnection[Any], query: LiteralString, employee_id: Any
) -> list[dict[str, Any]]:
    await ensure_visible(conn, employee_id)
    return [with_version(r) for r in await fetch_all(conn, query, (employee_id,))]


async def names(conn: AsyncConnection[Any], employee_id: Any) -> list[dict[str, Any]]:
    return await _history(conn, _NAMES, employee_id)


async def addresses(conn: AsyncConnection[Any], employee_id: Any) -> list[dict[str, Any]]:
    return await _history(conn, _ADDRESSES, employee_id)


async def postings(conn: AsyncConnection[Any], employee_id: Any) -> list[dict[str, Any]]:
    return await _history(conn, _POSTINGS, employee_id)


async def status_history(conn: AsyncConnection[Any], employee_id: Any) -> list[dict[str, Any]]:
    return await _history(conn, _STATUS_HISTORY, employee_id)


async def class_history(conn: AsyncConnection[Any], employee_id: Any) -> list[dict[str, Any]]:
    return await _history(conn, _CLASS_HISTORY, employee_id)


async def service_book(conn: AsyncConnection[Any], employee_id: Any) -> list[dict[str, Any]]:
    """hr.service_book: date order; disciplinary rows only where the database allows."""
    return await _history(conn, _SERVICE_BOOK, employee_id)


async def pay_history(conn: AsyncConnection[Any], employee_id: Any) -> list[dict[str, Any]]:
    return await _history(conn, _PAY_HISTORY, employee_id)


# Quotas -----------------------------------------------------------------------------------

_QUOTAS: LiteralString = (
    "SELECT q.*, qt.quota_code, qt.name_en AS quota_name_en FROM hr.employee_quotas q"
    " JOIN hr.quota_types qt ON qt.id = q.quota_type_id WHERE q.employee_id = %s ORDER BY qt.sort_order"
)
_INSERT_QUOTA: LiteralString = (
    "INSERT INTO hr.employee_quotas (employee_id, quota_type_id, certificate_no) VALUES (%s, %s, %s)"
    " RETURNING *"
)


async def quotas(conn: AsyncConnection[Any], employee_id: Any) -> list[dict[str, Any]]:
    return await _history(conn, _QUOTAS, employee_id)


async def add_quota(conn: AsyncConnection[Any], employee_id: Any, body: QuotaIn) -> dict[str, Any]:
    await ensure_visible(conn, employee_id)
    row = await fetch_one(conn, _INSERT_QUOTA, (employee_id, body.quota_type_id, body.certificate_no))
    assert row is not None  # noqa: S101
    return with_version(row)


async def update_quota(conn: AsyncConnection[Any], quota_id: uuid.UUID, version: str, changes: dict) -> dict:
    return await apply_update(conn, ("hr", "employee_quotas"), quota_id, version, changes, {"certificate_no"})


# NID / E-TIN ------------------------------------------------------------------------------

_SECRET_FIELDS = {"nid": ("nid_last4", "nid_enc"), "etin": ("etin_last4", "etin_enc")}
_SET_SECRET: LiteralString = "SELECT hr.set_employee_secret(%s, %s, %s)"  # noqa: S105 - SQL text, not a secret
_REVEAL: LiteralString = "SELECT hr.reveal_employee_secret(%s, %s)"


async def set_secret(conn: AsyncConnection[Any], employee_id: Any, field: str, value: str) -> dict[str, Any]:
    """Stores the value encrypted (the database needs app.enc_key, set for this
    transaction only). Returns the last 4 characters only. The value is passed only as a
    bound parameter and never logged or returned."""
    last4_column, rule_field = _SECRET_FIELDS[field]
    rules = await load_rules(conn, RESOURCE)
    rules.check_editable([rule_field])
    await ensure_visible(conn, employee_id)
    await conn.execute(_SET_SECRET, (employee_id, field, value))
    query = sql.SQL("SELECT {} FROM hr.employees WHERE id = %s").format(sql.Identifier(last4_column))
    async with conn.cursor() as cur:
        await cur.execute(query, (employee_id,))
        found = await cur.fetchone()
    return {"field": field, "last4": found[0] if found else None}


async def reveal(conn: AsyncConnection[Any], employee_id: Any, field: str) -> dict[str, Any]:
    """The full value; the database checks the field rule and logs the reveal. Any
    refusal is 403 'not_permitted'."""
    try:
        value = await fetch_val(conn, _REVEAL, (employee_id, field))
    except psycopg.Error as exc:
        if exc.sqlstate == "42501":
            raise AppError(403, "not_permitted", f"You may not reveal the {field.upper()}.") from None
        raise
    if value is None:
        raise AppError(404, "not_found", f"No {field.upper()} is stored for this employee.")
    return {"field": field, "value": value}


# Photo / signature ------------------------------------------------------------------------

_DOCUMENT: LiteralString = (
    "SELECT employee_id, doc_kind, mime_type, is_active FROM hr.documents WHERE id = %s"
)
_IMAGE_TYPES = ("image/jpeg", "image/png")


async def set_image(
    conn: AsyncConnection[Any], employee_id: Any, kind: str, document_id: Any
) -> dict[str, Any]:
    """kind is 'photo' or 'signature': the document must be that employee's, active, of
    that kind and an image."""
    column = {"photo": "photo_document_id", "signature": "signature_document_id"}[kind]
    rules = await load_rules(conn, RESOURCE)
    rules.check_editable([column])
    await ensure_visible(conn, employee_id)
    document = await fetch_one(conn, _DOCUMENT, (document_id,))
    if document is None or document["employee_id"] != employee_id:
        raise AppError(404, "not_found", "The document was not found for this employee.")
    if document["doc_kind"] != kind or not document["is_active"] or document["mime_type"] not in _IMAGE_TYPES:
        raise AppError(
            422,
            "wrong_document",
            f"The document must be an active {kind} image (JPEG or PNG).",
            {"doc_kind": document["doc_kind"], "mime_type": document["mime_type"]},
        )
    query = sql.SQL("UPDATE hr.employees SET {} = %s WHERE id = %s").format(sql.Identifier(column))
    async with conn.cursor() as cur:
        await cur.execute(query, (document_id, employee_id))
        if cur.rowcount == 0:
            raise AppError(403, "forbidden", "You may not change this employee.")
    return await record(conn, employee_id)
