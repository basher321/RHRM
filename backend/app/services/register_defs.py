# ruff: noqa: S608 - every SQL text here is built only from constants in this file;
# request values are always bound parameters (see app/services/registers.py).
"""Register definitions (spec 35): one per design screen, keyed by the design item key
(module.item) or a child key (module.item.child) used inside a screen's view drawer.

Each source is a constant SELECT over the step 1-23 tables and report views; joins to
hr.employees keep every row inside the user's row-level-security scope. Money columns end
in _poisha; the frontend shows them in Taka.
"""

from dataclasses import replace
from typing import Any, LiteralString

from app.listing import F
from app.services.registers import Action, Register

# Current name / designation / office of t.employee_id (current rows have effective_to NULL).
NAME: LiteralString = (
    "(SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = t.employee_id"
    " AND n.effective_to IS NULL ORDER BY n.effective_from DESC LIMIT 1) AS employee_name_en"
)
DESIG: LiteralString = (
    "(SELECT d.short_name FROM hr.employee_postings p JOIN hr.designations d ON d.id = p.designation_id"
    " WHERE p.employee_id = t.employee_id AND p.effective_to IS NULL ORDER BY p.effective_from DESC LIMIT 1)"
    " AS designation_short_name"
)
OFFICE: LiteralString = (
    "(SELECT o.name_en FROM hr.employee_postings p JOIN hr.offices o ON o.id = p.office_id"
    " WHERE p.employee_id = t.employee_id AND p.effective_to IS NULL ORDER BY p.effective_from DESC LIMIT 1)"
    " AS posting_office_name_en"
)
EMP: LiteralString = "e.employee_no, " + NAME + ", " + DESIG + ", " + OFFICE
JOIN_EMP: LiteralString = " JOIN hr.employees e ON e.id = t.employee_id"

EMP_FIELDS = {
    "employee": F("employee_id", "uuid"),
    "employee_no": F("employee_no", "text", sortable=True),
    "employee_name": F("employee_name_en", "text", sortable=True),
}
EMP_TEXT = ("employee_no", "employee_name_en")


def status_actions(*steps: tuple[str, str, str, tuple[str, ...]]) -> dict[str, Action]:
    """(action name, permission, new status, asked columns) -> set-status actions."""
    return {name: Action(perm=perm, set={"status": status}, ask=ask) for name, perm, status, ask in steps}


ISSUE_CANCEL = status_actions(("issue", "approve", "issued", ()), ("cancel", "edit", "cancelled", ()))

R: dict[str, Register] = {}

# --- Personal records ------------------------------------------------------------------

R["sb.sb"] = Register(
    resource="service_events",
    table="service_book_legacy",
    source="SELECT t.*, " + EMP + " FROM hr.service_book_legacy t" + JOIN_EMP,
    fields={**EMP_FIELDS, "event_date": F("event_date", "date", sortable=True)},
    text=(*EMP_TEXT, "particulars", "order_no", "office_text"),
    sort="-event_date",
    create=(
        "employee_id",
        "particulars",
        "office_text",
        "post_text",
        "designation_text",
        "appointment_date",
        "appointment_nature",
        "grade_text",
        "pay_scale_text",
        "basic_poisha",
        "suspension_days",
        "charge_sheet_text",
        "charge_decision_text",
        "termination_date",
        "termination_reason",
    ),
    edit=(
        "particulars",
        "office_text",
        "post_text",
        "designation_text",
        "appointment_date",
        "appointment_nature",
        "grade_text",
        "pay_scale_text",
        "basic_poisha",
        "suspension_days",
        "charge_sheet_text",
        "charge_decision_text",
        "termination_date",
        "termination_reason",
    ),
    required=("employee_id", "event_date"),
    # Design: no separate entry date; the entry is dated by its appointment or termination date.
    create_defaults={
        "event_date": "SELECT coalesce(%(appointment_date)s::date, %(termination_date)s::date, current_date)"
    },
)
R["nom.nom"] = Register(
    resource="nominees",
    table="nominees",
    # Design: one row per nominee; submit / verify / reject act on the nominee's declaration.
    source=(
        "SELECT t.id, t.declaration_id, t.name_en, t.relation, t.relation_other,"
        " coalesce(t.relation_other, initcap(t.relation)) AS relation_text, t.share_bps, t.id_kind,"
        " t.id_last4, t.photo_document_id, t.comments, t.created_at, t.updated_at,"
        " coalesce(t.age_years, date_part('year', age(current_date, t.date_of_birth))::int) AS age,"
        " nd.employee_id, nd.scheme_id, nd.status, nd.reject_reason, s.name_en AS scheme_name_en, "
        + EMP.replace("t.employee_id", "nd.employee_id")
        + " FROM hr.nominees t JOIN hr.nominee_declarations nd ON nd.id = t.declaration_id"
        " JOIN hr.nominee_schemes s ON s.id = nd.scheme_id JOIN hr.employees e ON e.id = nd.employee_id"
    ),
    fields={
        **EMP_FIELDS,
        "scheme": F("scheme_id", "uuid"),
        "status": F("status", "text"),
        "nominee": F("name_en", "text", sortable=True),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=(*EMP_TEXT, "name_en", "scheme_name_en"),
    sort="-created",
    create=(
        "employee_id",
        "scheme_id",
        "name_en",
        "relation_text",
        "age_years",
        "share_bps",
        "id_number",
        "comments",
    ),
    edit=("name_en", "share_bps", "age_years", "comments", "photo_document_id"),
    required=("employee_id", "scheme_id", "name_en", "relation_text", "share_bps"),
    create_call="SELECT hr.add_design_nominee(%s, %s, %s, %s, %s::smallint, %s::integer, %s, %s)",
    need_enc_key=True,
    actions={
        "submit": Action(perm="edit", call="SELECT hr.nominee_declaration_step(%s, 'submitted')"),
        "verify": Action(perm="approve", call="SELECT hr.nominee_declaration_step(%s, 'verified')"),
        "reject": Action(
            perm="approve",
            call="SELECT hr.nominee_declaration_step(%s, 'rejected', %s)",
            ask=("reject_reason",),
            required=("reject_reason",),
        ),
    },
)
R["nom.nom.nominees"] = Register(
    resource="nominees",
    table="nominees",
    source=(
        "SELECT t.id, t.declaration_id, t.name_en, t.name_bn, t.relation, t.relation_other, t.date_of_birth,"
        " t.share_bps, t.id_kind, t.id_last4, t.guardian_name, t.guardian_relation, t.address, t.mobile,"
        " t.comments, t.sort_order, t.created_at, t.updated_at,"
        " date_part('year', age(current_date, t.date_of_birth))::int AS age,"
        " d.employee_id, d.scheme_id, s.name_en AS scheme_name_en, d.status AS declaration_status"
        " FROM hr.nominees t JOIN hr.nominee_declarations d ON d.id = t.declaration_id"
        " JOIN hr.nominee_schemes s ON s.id = d.scheme_id"
        " JOIN hr.employees e ON e.id = d.employee_id"
    ),
    fields={
        "parent": F("declaration_id", "uuid"),
        "employee": F("employee_id", "uuid"),
        "name": F("name_en", "text", sortable=True),
    },
    text=("name_en", "name_bn"),
    sort="name",
    create=(
        "declaration_id",
        "name_en",
        "name_bn",
        "relation",
        "relation_other",
        "date_of_birth",
        "share_bps",
        "id_kind",
        "guardian_name",
        "guardian_relation",
        "address",
        "mobile",
        "comments",
    ),
    edit=(
        "name_en",
        "name_bn",
        "relation",
        "relation_other",
        "date_of_birth",
        "share_bps",
        "id_kind",
        "guardian_name",
        "guardian_relation",
        "address",
        "mobile",
        "comments",
    ),
    required=("declaration_id", "name_en", "relation", "date_of_birth", "share_bps", "id_kind"),
)

# --- Career and posting ----------------------------------------------------------------

R["trf.req"] = Register(
    resource="transfers",
    table="transfer_requests",
    source=(
        "SELECT t.*, "
        + EMP
        + ", d1.name_en AS desired_office_name_en, d2.name_en AS alternative_office_name_en"
        " FROM hr.transfer_requests t LEFT JOIN hr.offices d1 ON d1.id = t.desired_office_id"
        " LEFT JOIN hr.offices d2 ON d2.id = t.alternative_office_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "kind": F("request_kind", "text"),
        "desired_office": F("desired_office_id", "uuid"),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=(*EMP_TEXT, "reason", "desired_office_name_en"),
    sort="-created",
    create=("employee_id", "request_kind", "desired_office_id", "alternative_office_id", "reason"),
    edit=("desired_office_id", "alternative_office_id", "reason"),
    required=("employee_id", "request_kind", "reason"),
    create_defaults={"request_kind": "SELECT 'transfer'"},
    actions={
        **status_actions(("forward", "edit", "forwarded", ()), ("withdraw", "edit", "withdrawn", ())),
        "accept": Action(perm="approve", set={"status": "accepted"}, ask=("decision_note",)),
        "reject": Action(
            perm="approve", set={"status": "rejected"}, ask=("decision_note",), required=("decision_note",)
        ),
    },
)

R["promo.cycle"] = Register(
    resource="promotions",
    table="promotion_candidates",
    # Design: one row per employee; the June / December cycle is found or opened on save.
    source=(
        "SELECT t.*, " + EMP + ", c.cycle_year, c.cycle_month, c.cycle_code,"
        " f.short_name AS from_designation_short_name, d.short_name AS to_designation_short_name,"
        " c.to_designation_id"
        " FROM hr.promotion_candidates t JOIN hr.promotion_cycles c ON c.id = t.cycle_id"
        " JOIN hr.designations f ON f.id = c.from_designation_id"
        " JOIN hr.designations d ON d.id = c.to_designation_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "result": F("result", "text"),
        "year": F("cycle_year", "int", sortable=True),
        "month": F("cycle_month", "int"),
        "to_designation": F("to_designation_id", "uuid"),
    },
    text=(*EMP_TEXT, "cycle_code"),
    sort="-year",
    create=("employee_id", "cycle_month", "cycle_year", "to_designation_id", "result", "remarks"),
    edit=("result", "remarks"),
    required=("employee_id", "cycle_month", "cycle_year", "to_designation_id"),
    create_call="SELECT hr.add_design_promotion_candidate(%s, %s::smallint, %s::smallint, %s, %s, %s)",
)
R["promo.cycle.candidates"] = Register(
    resource="promotions",
    table="promotion_candidates",
    source=(
        "SELECT t.*, " + EMP + ", round(t.years_in_designation_x100 / 100.0, 2) AS years_in_designation"
        " FROM hr.promotion_candidates t" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "parent": F("cycle_id", "uuid"),
        "result": F("result", "text"),
        "rank": F("seniority_rank", "int", sortable=True),
    },
    text=EMP_TEXT,
    sort="rank",
    edit=("board_marks_x100", "remarks"),
    actions={
        "recommend": Action(perm="approve", set={"result": "recommended"}, ask=("remarks",)),
        "not_recommend": Action(perm="approve", set={"result": "not_recommended"}, ask=("remarks",)),
        "defer": Action(perm="approve", set={"result": "deferred"}, ask=("remarks",)),
    },
)

R["promo.vac"] = Register(
    resource="promotions",
    table="vacant_posts",
    source=(
        "SELECT t.*, d.short_name AS designation_short_name, o.name_en AS office_name_en"
        " FROM hr.vacant_posts t JOIN hr.designations d ON d.id = t.designation_id"
        " JOIN hr.offices o ON o.id = t.office_id"
    ),
    fields={
        "office": F("office_id", "uuid"),
        "designation": F("designation_id", "uuid"),
        "vacant_since": F("vacant_since", "date", sortable=True),
        "office_name": F("office_name_en", "text", sortable=True),
        "active": F("is_active", "bool"),
    },
    text=("office_name_en", "designation_short_name", "comments"),
    sort="office_name",
    create=("designation_id", "office_id", "vacant_since", "comments"),
    edit=("designation_id", "office_id", "vacant_since", "comments"),
    required=("designation_id", "office_id"),
    actions={"deactivate": Action(perm="edit", set={"is_active": False})},
)
R["promo.info"] = Register(
    resource="promotions",
    table="promotion_info_sheets",
    source=(
        "SELECT t.*, " + EMP + ", e.date_of_birth, hd.name_en AS home_district_name_en,"
        " (SELECT x.exam_name FROM hr.v_employee_highest_education x WHERE x.employee_id = t.employee_id)"
        " AS highest_exam_name"
        " FROM hr.promotion_info_sheets t"
        + JOIN_EMP
        + " LEFT JOIN hr.geo_districts hd ON hd.id = e.home_district_id"
    ),
    fields={
        **EMP_FIELDS,
        "active": F("is_active", "bool"),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=(*EMP_TEXT, "comments"),
    sort="employee_name",
    create=("employee_id", "comments"),
    edit=("comments",),
    required=("employee_id",),
    actions={"deactivate": Action(perm="edit", set={"is_active": False})},
)
R["acr.acr"] = Register(
    resource="acr",
    table="acrs",
    source=(
        "SELECT t.*, " + EMP + ", rn.name_en AS rater_name_en, cn.name_en AS countersigner_name_en,"
        " tp.name_en AS template_name_en, tp.template_code,"
        " round(t.total_score_x100 / 100.0, 2) AS total_score,"
        " (SELECT x.employee_no FROM hr.employees x WHERE x.id = t.rater_employee_id) AS rater_no"
        " FROM hr.acrs t JOIN hr.acr_form_templates tp ON tp.id = t.template_id"
        " LEFT JOIN hr.employee_names rn ON rn.employee_id = t.rater_employee_id AND rn.effective_to IS NULL"
        " LEFT JOIN hr.employee_names cn ON cn.employee_id = t.countersigner_employee_id AND"
        " cn.effective_to IS NULL" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "year": F("acr_year", "int", sortable=True),
        "status": F("status", "text"),
        "due_date": F("due_date", "date", sortable=True),
        "rater": F("rater_employee_id", "uuid"),
    },
    text=(*EMP_TEXT, "rater_name_en"),
    sort="-year",
    create=(
        "employee_id",
        "acr_year",
        "template_code",
        "rater_employee_id",
        "comments",
    ),
    create_virtual=("template_code",),
    create_defaults={
        "template_id": "SELECT id FROM hr.acr_form_templates WHERE template_code = %(template_code)s",
        "office_id": "(SELECT p.office_id FROM hr.employee_postings p WHERE p.employee_id = %(employee_id)s"
        " AND p.effective_from <= current_date"
        " AND (p.effective_to IS NULL OR current_date < p.effective_to))",
        "period_from": "SELECT make_date(%(acr_year)s::int, 1, 1)",
        "period_to": "SELECT make_date(%(acr_year)s::int, 12, 31)",
        "due_date": "SELECT make_date(%(acr_year)s::int + 1, 1, 31)",
    },
    edit=("rater_comment", "countersigner_comment"),
    required=(
        "employee_id",
        "acr_year",
        "period_from",
        "period_to",
        "template_id",
        "office_id",
        "rater_employee_id",
        "due_date",
    ),
    actions={
        **status_actions(
            ("self_submit", "edit", "self_submitted", ()),
            ("marks_checked", "approve", "marks_checked", ()),
            ("accept", "edit", "accepted", ()),
            ("finalise", "approve", "final", ()),
            ("cancel", "approve", "cancelled", ()),
        ),
        "rate": Action(perm="edit", set={"status": "rated"}, ask=("rater_comment",)),
        "countersign": Action(perm="edit", set={"status": "countersigned"}, ask=("countersigner_comment",)),
        "dispute": Action(
            perm="edit",
            set={"status": "disputed"},
            ask=("employee_response_note",),
            required=("employee_response_note",),
        ),
    },
)

R["acr.rater"] = Register(
    resource="acr",
    table="acr_rater_changes",
    source=(
        "SELECT t.*, a.employee_id, a.acr_year, "
        + EMP.replace("t.employee_id", "a.employee_id")
        + ", (SELECT x.employee_no FROM hr.employees x WHERE x.id = t.old_employee_id) AS old_rater_no,"
        " (SELECT x.employee_no FROM hr.employees x WHERE x.id = t.new_employee_id) AS new_rater_no,"
        " t.created_at AS updated_at"
        " FROM hr.acr_rater_changes t JOIN hr.acrs a ON a.id = t.acr_id"
        " JOIN hr.employees e ON e.id = a.employee_id"
    ),
    fields={
        **EMP_FIELDS,
        "role": F("role", "text"),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=(*EMP_TEXT, "reason"),
    sort="-created",
    create=("employee_id", "new_employee_id", "reason"),
    required=("employee_id", "new_employee_id"),
    create_call="SELECT hr.replace_rater_for_employee(%s, %s, %s)",
)
# --- Pay fixation ------------------------------------------------------------------------

R["fix.fix"] = Register(
    resource="pay_fixation",
    table="pay_fixations",
    source=(
        "SELECT t.*, " + EMP + ", g.grade_no, s.scale_code, s.name_en AS pay_scale_name_en,"
        " (SELECT p.basic_poisha FROM hr.pay_fixations p WHERE p.employee_id = t.employee_id"
        "   AND p.status = 'issued' AND p.effective_from < t.effective_from"
        "   ORDER BY p.effective_from DESC LIMIT 1) AS old_basic_poisha"
        " FROM hr.pay_fixations t JOIN hr.pay_grades g ON g.id = t.pay_grade_id"
        " JOIN hr.pay_scales s ON s.id = g.pay_scale_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "kind": F("fixation_kind", "text"),
        "status": F("status", "text"),
        "effective_from": F("effective_from", "date", sortable=True),
        "grade": F("grade_no", "int"),
    },
    text=(*EMP_TEXT, "order_no"),
    sort="-effective_from",
    create=(
        "employee_id",
        "pay_grade_id",
        "step_no",
        "basic_poisha",
        "personal_pay_poisha",
        "fixation_kind",
        "source_punishment_id",
        "order_no",
        "order_date",
        "effective_from",
        "remarks",
    ),
    edit=(
        "pay_grade_id",
        "step_no",
        "basic_poisha",
        "personal_pay_poisha",
        "order_no",
        "order_date",
        "effective_from",
        "remarks",
    ),
    required=("employee_id", "pay_grade_id", "step_no", "basic_poisha", "fixation_kind", "effective_from"),
    actions=ISSUE_CANCEL,
    # Design: grade and step are not asked; the grade of the current scale holding a step of
    # the new basic pay (the designation's grade first), and that step.
    create_defaults={
        "pay_grade_id": (
            "SELECT g.id FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id"
            " JOIN hr.pay_grade_steps st ON st.pay_grade_id = g.id AND st.basic_poisha = %(basic_poisha)s"
            " WHERE s.is_current AND g.is_active"
            " ORDER BY (g.grade_no = (SELECT d.default_grade_no FROM hr.employee_postings p"
            "   JOIN hr.designations d ON d.id = p.designation_id WHERE p.employee_id = %(employee_id)s"
            "   AND p.effective_from <= coalesce(%(effective_from)s::date, current_date)"
            "   AND (p.effective_to IS NULL"
            "     OR coalesce(%(effective_from)s::date, current_date) < p.effective_to)))"
            " DESC NULLS LAST, g.grade_no LIMIT 1"
        ),
        "step_no": (
            "SELECT st.step_no FROM hr.pay_grade_steps st"
            " WHERE st.pay_grade_id = %(pay_grade_id)s AND st.basic_poisha = %(basic_poisha)s"
        ),
        # A punishment fixation belongs to the employee's latest issued reduction punishment.
        "source_punishment_id": (
            "SELECT u.id FROM hr.punishments u WHERE %(fixation_kind)s = 'punishment_reduction'"
            " AND u.employee_id = %(employee_id)s AND u.status = 'issued'"
            " AND u.punishment_kind IN"
            " ('reduction_lower_scale', 'reduction_lower_grade', 'reduction_lower_post')"
            " ORDER BY u.effective_from DESC LIMIT 1"
        ),
    },
    default_messages={
        "pay_grade_id": "The new basic pay is not a step of any grade of the current pay scale.",
        "step_no": "The new basic pay is not a step of any grade of the current pay scale.",
    },
)

# --- Leave account (design leave.acc) ----------------------------------------------------

R["leave.acc"] = Register(
    resource="leave",
    table="leave_ledger",
    # One row per employee and leave type: this year's duty days, earned, at credit, taken,
    # the balance, PRL and encashment days, the latest remarks.
    source=(
        "SELECT t.employee_id::text || '-' || t.leave_type_id::text AS id, now() AS updated_at, t.*, "
        + EMP
        + ", lt.leave_code, lt.name_en AS leave_type_name_en,"
        " greatest(0, current_date - greatest(date_trunc('year', current_date)::date, e.joining_date) + 1)"
        " AS period_of_duty_days,"
        " round(t.earned_x100 / 100.0, 2) AS earned_days,"
        " round((t.opening_x100 + t.earned_x100) / 100.0, 2) AS at_credit_days,"
        " round(t.taken_x100 / 100.0, 2) AS taken_days, round(t.balance_x100 / 100.0, 2) AS balance_days,"
        " CASE WHEN lt.leave_code ILIKE '%%prl%%' THEN round(t.taken_x100 / 100.0, 2) END AS prl_days,"
        " round(t.encashed_x100 / 100.0, 2) AS encashment_days"
        " FROM (SELECT l.employee_id, l.leave_type_id,"
        "   coalesce(sum(l.days_x100) FILTER (WHERE l.entry_side = 'credit'"
        "     AND l.entry_date >= date_trunc('year', current_date)), 0)::int AS earned_x100,"
        "   coalesce(sum(CASE l.entry_side WHEN 'credit' THEN l.days_x100 ELSE -l.days_x100 END)"
        "     FILTER (WHERE l.entry_date < date_trunc('year', current_date)), 0)::int AS opening_x100,"
        "   coalesce(sum(l.days_x100) FILTER (WHERE l.entry_side = 'debit' AND l.entry_kind = 'taken'"
        "     AND l.entry_date >= date_trunc('year', current_date)), 0)::int AS taken_x100,"
        "   coalesce(sum(l.days_x100) FILTER (WHERE l.entry_kind = 'encashed'), 0)::int AS encashed_x100,"
        "   sum(CASE l.entry_side WHEN 'credit' THEN l.days_x100 ELSE -l.days_x100 END)"
        "     FILTER (WHERE l.entry_date <= current_date)::int AS balance_x100,"
        "   (array_agg(l.remarks ORDER BY l.created_at DESC))[1] AS remarks"
        "  FROM hr.leave_ledger l GROUP BY l.employee_id, l.leave_type_id) t"
        " JOIN hr.leave_types lt ON lt.id = t.leave_type_id" + JOIN_EMP
    ),
    fields={**EMP_FIELDS, "type": F("leave_type_id", "uuid")},
    text=(*EMP_TEXT, "leave_type_name_en"),
    sort="employee_name",
    create=("employee_id", "leave_type_id", "balance_x100", "remarks"),
    required=("employee_id", "leave_type_id", "balance_x100"),
    create_call="SELECT hr.set_design_leave_balance(%s, %s, %s::integer, %s)",
)

# --- Training ---------------------------------------------------------------------------

R["train.cal"] = Register(
    resource="training",
    table="training_calendar_items",
    # Design: one row per course of the year's calendar (spec 10 a).
    source=(
        "SELECT t.*, c.fiscal_year, c.status, hr.fiscal_year_label(c.fiscal_year) AS fiscal_year_label,"
        " k.title_en AS course_title_en"
        " FROM hr.training_calendar_items t JOIN hr.training_calendars c ON c.id = t.calendar_id"
        " JOIN hr.training_courses k ON k.id = t.course_id"
    ),
    fields={
        "year": F("fiscal_year", "int", sortable=True),
        "status": F("status", "text"),
        "course": F("course_title_en", "text", sortable=True),
    },
    text=("course_title_en", "trainee_level", "comments"),
    sort="-year",
    create=(
        "course_id",
        "trainee_level",
        "duration_days",
        "planned_batches",
        "trainees_per_batch",
        "comments",
    ),
    edit=("trainee_level", "duration_days", "planned_batches", "trainees_per_batch", "comments"),
    required=("course_id", "duration_days"),
    create_call=("SELECT hr.add_design_calendar_item(%s, %s, %s::smallint, %s::smallint, %s::smallint, %s)"),
)
R["train.cal.items"] = Register(
    resource="training",
    table="training_calendar_items",
    source=(
        "SELECT t.*, c.title_en AS course_title_en, c.trainee_level, c.duration_value, c.duration_unit"
        " FROM hr.training_calendar_items t JOIN hr.training_courses c ON c.id = t.course_id"
    ),
    fields={"parent": F("calendar_id", "uuid"), "course": F("course_title_en", "text", sortable=True)},
    text=("course_title_en", "comments"),
    sort="course",
    create=(
        "calendar_id",
        "course_id",
        "planned_batches",
        "trainees_per_batch",
        "planned_quarter",
        "comments",
    ),
    edit=("planned_batches", "trainees_per_batch", "planned_quarter", "comments"),
    required=("calendar_id", "course_id", "planned_batches", "trainees_per_batch"),
)

R["train.hist"] = Register(
    resource="training",
    table="employee_external_trainings",
    source=(
        "SELECT x.*, " + EMP.replace("t.employee_id", "x.employee_id") + " FROM ("
        " SELECT t.id, t.employee_id, t.training_type AS source, t.course_title,"
        "  t.institute_text AS institute,"
        "  t.institute_text, t.from_date, t.to_date, t.training_type,"
        "  coalesce(t.duration_text, t.duration_value || ' ' || t.duration_unit) AS duration_text,"
        "  t.feedback_score, t.remarks, NULL::text AS certificate_no, true AS editable,"
        "  t.title_text, t.evaluation_text,"
        "  t.created_at, t.updated_at FROM hr.employee_external_trainings t"
        " UNION ALL"
        " SELECT n.id, n.employee_id, 'in_house', c.title_en, i.name_en, NULL, b.start_date, b.end_date,"
        "  'in_house', c.duration_value || ' ' || c.duration_unit,"
        "  (SELECT round(avg(f.rating_x100) / 100.0)::smallint FROM hr.training_feedback f"
        "    WHERE f.nomination_id = n.id), n.result_text, n.certificate_no, false,"
        "  NULL::text, NULL::text,"
        "  n.created_at, n.updated_at"
        "  FROM hr.training_nominations n JOIN hr.training_batches b ON b.id = n.batch_id"
        "  JOIN hr.training_courses c ON c.id = b.course_id JOIN hr.training_institutes i ON i.id ="
        " b.institute_id"
        "  WHERE n.status = 'completed'"
        ") x JOIN hr.employees e ON e.id = x.employee_id"
    ),
    fields={
        **EMP_FIELDS,
        "source": F("source", "text"),
        "from_date": F("from_date", "date", sortable=True),
        "course": F("course_title", "text", sortable=True),
    },
    text=(*EMP_TEXT, "course_title", "institute"),
    sort="-from_date",
    create=(
        "employee_id",
        "course_title",
        "duration_text",
        "institute_text",
        "from_date",
        "training_type",
        "feedback_score",
        "remarks",
        "title_text",
        "evaluation_text",
    ),
    edit=(
        "course_title",
        "duration_text",
        "institute_text",
        "from_date",
        "training_type",
        "feedback_score",
        "remarks",
        "title_text",
        "evaluation_text",
    ),
    required=("employee_id", "course_title"),
)

R["train.rq"] = Register(
    resource="training",
    table="training_requisitions",
    source=(
        "SELECT t.*, " + EMP + ", c.title_en AS course_title_en, o.name_en AS office_name_en,"
        " hr.fiscal_year_label(t.fiscal_year) AS fiscal_year_label,"
        " c.duration_value || ' ' || c.duration_unit AS duration_text"
        " FROM hr.training_requisitions t JOIN hr.training_courses c ON c.id = t.course_id"
        " JOIN hr.offices o ON o.id = t.office_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "year": F("fiscal_year", "int", sortable=True),
        "course": F("course_id", "uuid"),
        "office": F("office_id", "uuid"),
    },
    text=(*EMP_TEXT, "course_title_en", "reason"),
    sort="-year",
    create=("office_id", "employee_id", "course_id", "fiscal_year", "reason"),
    edit=("reason",),
    required=("office_id", "employee_id", "course_id", "fiscal_year"),
    create_defaults={
        "office_id": "(SELECT p.office_id FROM hr.employee_postings p WHERE p.employee_id = %(employee_id)s"
        " AND p.effective_from <= current_date"
        " AND (p.effective_to IS NULL OR current_date < p.effective_to))",
        "fiscal_year": (
            "SELECT (extract(year FROM current_date)"
            " - CASE WHEN extract(month FROM current_date) < 7 THEN 1 ELSE 0 END)::smallint"
        ),
    },
    actions={
        "accept": Action(perm="approve", set={"status": "accepted"}, ask=("decision_note",)),
        "reject": Action(
            perm="approve", set={"status": "rejected"}, ask=("decision_note",), required=("decision_note",)
        ),
        "fulfil": Action(perm="edit", set={"status": "fulfilled"}),
    },
)

# --- Medical, achievement, reward -----------------------------------------------------------

R["med.rules"] = Register(
    resource="medical_claims",
    table="medical_eligibility_rules",
    # Design: Claim Type, Eligible Scale ("Grade 1-9" or "1-9"), Maximum Claim Amount, Rule Description.
    source=(
        "SELECT t.*, k.name_en AS claim_type_name_en,"
        " 'Grade ' || t.grade_from || CASE WHEN t.grade_to <> t.grade_from THEN '-' || t.grade_to ELSE '' END"
        " AS eligible_scale"
        " FROM hr.medical_eligibility_rules t JOIN hr.medical_claim_types k ON k.id = t.claim_type_id"
    ),
    fields={"claim_type": F("claim_type_id", "uuid"), "from": F("effective_from", "date", sortable=True)},
    text=("claim_type_name_en", "remarks"),
    sort="-from",
    create=("claim_type_id", "eligible_scale", "max_per_claim_poisha", "remarks"),
    create_virtual=("eligible_scale",),
    create_defaults={
        "grade_from": (
            "SELECT coalesce(nullif(split_part("
            "regexp_replace(coalesce(%(eligible_scale)s, ''), '[^0-9-]', '', 'g'),"
            " '-', 1), '')::smallint, 1)"
        ),
        "grade_to": (
            "SELECT coalesce(nullif(split_part("
            "regexp_replace(coalesce(%(eligible_scale)s, ''), '[^0-9-]', '', 'g'),"
            " '-', 2), '')::smallint, %(grade_from)s::smallint, 20)"
        ),
        "covers": "SELECT 'both'",
        "reimburse_bps": "SELECT 10000",
        "effective_from": "SELECT current_date",
    },
    edit=("max_per_claim_poisha", "remarks"),
    required=("claim_type_id", "grade_from", "grade_to"),
)
# Claim types (spec 11 a: definition of the types of claims) - a master kept under setup.
R["set.claimtypes"] = Register(
    resource="medical_claims",
    table="medical_claim_types",
    source="SELECT t.* FROM hr.medical_claim_types t",
    fields={"code": F("claim_type_code", "text", sortable=True), "active": F("is_active", "bool")},
    text=("claim_type_code", "name_en", "name_bn"),
    sort="code",
    create=("claim_type_code", "name_en", "name_bn", "description", "needs_hospital", "sort_order"),
    edit=("name_en", "name_bn", "description", "needs_hospital", "sort_order", "is_active"),
    required=("claim_type_code", "name_en"),
)

R["med.reg"] = Register(
    resource="medical_claims",
    table="medical_claims",
    source=(
        "SELECT t.*, " + EMP + ", ct.name_en AS claim_type_name_en"
        " FROM hr.medical_claims t JOIN hr.medical_claim_types ct ON ct.id = t.claim_type_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "type": F("claim_type_id", "uuid"),
        "year": F("fiscal_year", "int", sortable=True),
        "treatment_from": F("treatment_from", "date", sortable=True),
        "claimed": F("claimed_amount_poisha", "money", sortable=True),
    },
    text=(*EMP_TEXT, "claim_no", "patient_name", "hospital_name"),
    sort="-treatment_from",
    create=("employee_id", "claim_type_id", "claim_date", "claimed_amount_poisha", "comments"),
    edit=(
        "patient_kind",
        "patient_name",
        "treatment_from",
        "treatment_to",
        "hospital_name",
        "diagnosis_text",
        "claimed_amount_poisha",
    ),
    required=(
        "employee_id",
        "claim_type_id",
        "patient_kind",
        "patient_name",
        "treatment_from",
        "treatment_to",
        "fiscal_year",
        "claimed_amount_poisha",
    ),
    create_defaults={
        "claim_date": "SELECT current_date",
        "patient_kind": "SELECT 'self'",
        "patient_name": (
            "SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = %(employee_id)s"
            " AND n.effective_to IS NULL ORDER BY n.effective_from DESC LIMIT 1"
        ),
        "treatment_from": "SELECT %(claim_date)s::date",
        "treatment_to": "SELECT %(claim_date)s::date",
        "fiscal_year": (
            "SELECT (extract(year FROM %(claim_date)s::date)"
            " - CASE WHEN extract(month FROM %(claim_date)s::date) < 7 THEN 1 ELSE 0 END)::smallint"
        ),
    },
    actions={
        "calculate": Action(perm="edit", call="SELECT hr.calculate_medical_claim(%s)"),
        "check": Action(perm="edit", set={"status": "checked"}),
        "approve": Action(
            perm="approve",
            set={"status": "approved"},
            ask=("passed_amount_poisha", "deduction_reason"),
            required=("passed_amount_poisha",),
        ),
        "reject": Action(
            perm="approve", set={"status": "rejected"}, ask=("reject_reason",), required=("reject_reason",)
        ),
        "pay": Action(
            perm="approve",
            set={"status": "paid"},
            ask=("paid_on", "paid_via", "payment_ref"),
            required=("paid_on", "paid_via"),
        ),
        "withdraw": Action(perm="edit", set={"status": "withdrawn"}),
    },
)


def _achievement(kind: LiteralString) -> Register:
    return Register(
        resource="rewards",
        table="achievements",
        source=(
            "SELECT t.*, " + EMP + ", o.name_en AS office_name_en FROM hr.achievements t"
            " JOIN hr.offices o ON o.id = t.office_id"
            + JOIN_EMP
            + " WHERE t.achievement_kind = '"
            + kind
            + "'"
        ),
        fields={
            **EMP_FIELDS,
            "status": F("status", "text"),
            "date": F("achievement_date", "date", sortable=True),
            "office": F("office_id", "uuid"),
        },
        text=(*EMP_TEXT, "subject", "order_no"),
        sort="-date",
        create=(
            "employee_id",
            "subject",
            "details",
            "achievement_date",
            "office_id",
            "reward_amount_poisha",
            "order_no",
            "order_date",
        ),
        create_fixed={"achievement_kind": kind},
        edit=(
            "subject",
            "details",
            "achievement_date",
            "office_id",
            "reward_amount_poisha",
            "order_no",
            "order_date",
        ),
        required=("employee_id", "subject", "achievement_date", "office_id"),
        create_defaults={
            "office_id": "(SELECT p.office_id FROM hr.employee_postings p"
            " WHERE p.employee_id = %(employee_id)s"
            " AND p.effective_from <= current_date"
            " AND (p.effective_to IS NULL OR current_date < p.effective_to))",
            "achievement_date": "SELECT current_date",
        },
        actions=ISSUE_CANCEL,
    )


R["ach.a"] = _achievement("special_achievement")
R["ach.r"] = _achievement("reward")

# --- Complaint / audit observation ---------------------------------------------------------

R["comp.comp"] = Register(
    resource="audit_observations",
    table="audit_observations",
    source=(
        "SELECT t.*, a.audit_no, a.audit_kind, ro.name_en AS raised_by_office_name_en,"
        " co.name_en AS concerned_office_name_en"
        " FROM hr.audit_observations t LEFT JOIN hr.audits a ON a.id = t.audit_id"
        " JOIN hr.offices ro ON ro.id = t.raised_by_office_id JOIN hr.offices co ON co.id ="
        " t.concerned_office_id"
    ),
    fields={
        "status": F("status", "text"),
        "source": F("source_kind", "text"),
        "part": F("icc_part", "text"),
        "raised_by": F("raised_by_kind", "text"),
        "office": F("concerned_office_id", "uuid"),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=("title", "description", "para_no", "audit_no", "concerned_office_name_en"),
    sort="-created",
    create=(
        "audit_id",
        "source_kind",
        "para_no",
        "raised_by_kind",
        "raised_by_office_id",
        "concerned_office_id",
        "department_text",
        "title",
        "description",
        "irregularity_amount_poisha",
    ),
    edit=(
        "para_no",
        "department_text",
        "title",
        "description",
        "irregularity_amount_poisha",
        "compliance_date",
        "bilateral_meeting_on",
        "trilateral_meeting_on",
    ),
    required=(
        "source_kind",
        "raised_by_kind",
        "raised_by_office_id",
        "concerned_office_id",
        "title",
        "description",
    ),
    actions={
        "classify": Action(
            perm="edit", set={"status": "classified"}, ask=("icc_part",), required=("icc_part",)
        ),
        "show_cause": Action(perm="edit", set={"status": "show_cause_issued"}),
        "reply": Action(perm="edit", set={"status": "reply_received"}),
        "send_hrd": Action(
            perm="edit", set={"status": "sent_to_hrd"}, ask=("sent_to_hrd_on",), required=("sent_to_hrd_on",)
        ),
        "settle": Action(
            perm="approve",
            set={"status": "settled"},
            ask=("settled_on", "settlement_note"),
            required=("settled_on",),
        ),
        "no_objection": Action(
            perm="approve", set={"status": "closed_no_objection"}, ask=("settlement_note",)
        ),
        "drop": Action(perm="approve", set={"status": "dropped"}, ask=("settlement_note",)),
        "charge_sheet": Action(
            perm="edit",
            call="SELECT hr.propose_charge_sheet_from_observation(%s, %s, %s)",
            ask=("employee_id", "allegations"),
            required=("employee_id", "allegations"),
        ),
    },
)

# --- Provident fund, advance, final grant ----------------------------------------------------

R["pf.idx"] = Register(
    resource="provident_fund",
    table="pf_accounts",
    source=(
        "SELECT t.*, " + EMP + ", o.name_en AS first_posting_office_name_en"
        " FROM hr.pf_accounts t JOIN hr.offices o ON o.id = t.first_posting_office_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "index_no": F("index_no", "text", sortable=True),
        "alphabet": F("alphabet", "text"),
        "opened_on": F("opened_on", "date", sortable=True),
    },
    text=(*EMP_TEXT, "index_no", "folio_no"),
    sort="index_no",
    create=(
        "employee_id",
        "alphabet",
        "index_no",
        "folio_no",
        "opened_on",
        "first_posting_office_id",
        "remarks",
    ),
    edit=("folio_no", "remarks"),
    required=("employee_id", "alphabet", "index_no", "opened_on", "first_posting_office_id"),
)

R["pf.chart"] = Register(
    resource="provident_fund",
    table="pf_charts",
    source=(
        "SELECT t.*, o.name_en AS office_name_en,"
        " (SELECT count(*) FROM hr.pf_chart_lines l WHERE l.chart_id = t.id) AS line_count,"
        " (SELECT coalesce(sum(l.grand_total_poisha), 0) FROM hr.pf_chart_lines l WHERE l.chart_id = t.id)"
        "   AS grand_total_poisha"
        " FROM hr.pf_charts t JOIN hr.offices o ON o.id = t.office_id"
    ),
    fields={
        "status": F("status", "text"),
        "office": F("office_id", "uuid"),
        "half": F("half_key", "text", sortable=True),
    },
    text=("office_name_en", "half_key"),
    sort="-half",
    create=("office_id", "half_key"),
    required=("office_id", "half_key"),
    actions={
        "submit": Action(perm="edit", set={"status": "submitted"}),
        "post": Action(perm="approve", set={"status": "posted"}),
        "return": Action(
            perm="approve", set={"status": "returned"}, ask=("return_note",), required=("return_note",)
        ),
    },
)
R["pf.chart.lines"] = Register(
    resource="provident_fund",
    table="pf_chart_lines",
    source=(
        "SELECT t.*, a.index_no, a.employee_id, "
        + EMP.replace("t.employee_id", "a.employee_id")
        + " FROM hr.pf_chart_lines t JOIN hr.pf_accounts a ON a.id = t.account_id"
        " JOIN hr.employees e ON e.id = a.employee_id"
    ),
    fields={"parent": F("chart_id", "uuid"), "index_no": F("index_no", "text", sortable=True)},
    text=("index_no", "employee_no", "employee_name_en"),
    sort="index_no",
    create=(
        "chart_id",
        "account_id",
        "months",
        "basic_poisha",
        "rate_bps",
        "current_poisha",
        "arrear_poisha",
        "advance_recovery_poisha",
        "advance_id",
    ),
    edit=("months", "basic_poisha", "rate_bps", "current_poisha", "arrear_poisha", "advance_recovery_poisha"),
    required=("chart_id", "account_id", "months", "basic_poisha", "rate_bps", "current_poisha"),
)

R["pf.ledger"] = Register(
    resource="provident_fund",
    table="pf_accounts",
    source=(
        "SELECT v.entry_id AS id, v.*, a.employee_id, "
        + EMP.replace("t.employee_id", "a.employee_id")
        + ", v.created_at AS updated_at FROM hr.v_pf_ledger v JOIN hr.pf_accounts a ON a.id = v.account_id"
        " JOIN hr.employees e ON e.id = a.employee_id"
    ),
    fields={
        **EMP_FIELDS,
        "account": F("account_id", "uuid"),
        "index_no": F("index_no", "text", sortable=True),
        "date": F("entry_date", "date", sortable=True),
        "half": F("half_key", "text"),
        "kind": F("entry_kind", "text"),
        "office": F("office_id", "uuid"),
    },
    text=("index_no", "employee_no", "employee_name_en", "remarks"),
    sort="-date",
)

R["pf.bal"] = Register(
    resource="provident_fund",
    table="pf_accounts",
    source=(
        "SELECT row_number() OVER (ORDER BY v.office_name, v.half_key, v.index_no) AS id, v.*, now() AS"
        " updated_at"
        " FROM hr.v_pf_balancing_register v"
    ),
    fields={
        "office": F("office_id", "uuid"),
        "half": F("half_key", "text", sortable=True),
        "index_no": F("index_no", "text", sortable=True),
        "alphabet": F("alphabet", "text"),
    },
    text=("index_no", "folio_no", "employee_name", "office_name"),
    sort="index_no",
)

R["adv.adv"] = Register(
    resource="provident_fund",
    table="pf_advances",
    source=(
        "SELECT t.*, a.index_no, a.employee_id, " + EMP.replace("t.employee_id", "a.employee_id") + ","
        " hr.pf_balance(t.account_id, current_date) AS pf_balance_poisha"
        " FROM hr.pf_advances t JOIN hr.pf_accounts a ON a.id = t.account_id"
        " JOIN hr.employees e ON e.id = a.employee_id"
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "kind": F("advance_kind", "text"),
        "applied_on": F("applied_on", "date", sortable=True),
        "index_no": F("index_no", "text", sortable=True),
    },
    text=(*EMP_TEXT, "index_no", "purpose"),
    sort="-applied_on",
    create=("account_id", "advance_kind", "applied_on", "purpose", "requested_poisha"),
    edit=("advance_kind", "applied_on", "purpose", "requested_poisha"),
    required=("account_id", "advance_kind", "applied_on", "purpose", "requested_poisha"),
    actions={
        "approve": Action(
            perm="approve",
            set={"status": "approved"},
            ask=("approved_poisha", "installments"),
            required=("approved_poisha",),
        ),
        "disburse": Action(
            perm="approve", set={"status": "disbursed"}, ask=("disbursed_on",), required=("disbursed_on",)
        ),
        "reject": Action(
            perm="approve", set={"status": "rejected"}, ask=("reject_reason",), required=("reject_reason",)
        ),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)

R["grant.g"] = Register(
    resource="provident_fund",
    table="pf_final_settlements",
    source=(
        "SELECT t.*, a.index_no, a.employee_id, "
        + EMP.replace("t.employee_id", "a.employee_id")
        + " FROM hr.pf_final_settlements t JOIN hr.pf_accounts a ON a.id = t.account_id"
        " JOIN hr.employees e ON e.id = a.employee_id"
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "date": F("settlement_date", "date", sortable=True),
        "index_no": F("index_no", "text", sortable=True),
    },
    text=(*EMP_TEXT, "index_no"),
    sort="-date",
    create=("account_id", "settlement_date"),
    required=("account_id", "settlement_date"),
    create_call="SELECT hr.propose_pf_final_settlement(%s, %s)",
    actions={
        "approve": Action(perm="approve", set={"status": "approved"}),
        "pay": Action(
            perm="approve", set={"status": "paid"}, ask=("paid_on", "payment_ref"), required=("paid_on",)
        ),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)

# --- Superannuation and welfare ------------------------------------------------------------

R["sup.prl"] = Register(
    resource="superannuation",
    table="prl_sanctions",
    source=(
        "SELECT t.*, "
        + EMP
        + ", d.short_name AS last_designation_short_name, o.name_en AS last_office_name_en"
        " FROM hr.prl_sanctions t LEFT JOIN hr.designations d ON d.id = t.last_designation_id"
        " LEFT JOIN hr.offices o ON o.id = t.last_office_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "despatch_date": F("despatch_date", "date", sortable=True),
        "prl_from": F("prl_from", "date", sortable=True),
    },
    text=(*EMP_TEXT, "despatch_no"),
    sort="-despatch_date",
    create=(
        "employee_id",
        "despatch_no",
        "despatch_date",
        "prl_from",
        "prl_to",
        "last_designation_id",
        "last_office_id",
    ),
    edit=("despatch_no", "despatch_date", "prl_from", "prl_to", "last_designation_id", "last_office_id"),
    required=("employee_id", "despatch_no", "despatch_date", "prl_from", "prl_to"),
    actions={
        "approve": Action(perm="approve", set={"status": "issued"}),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)

R["sup.sep"] = Register(
    resource="service_events",
    table="separations",
    source="SELECT t.*, " + EMP + " FROM hr.separations t" + JOIN_EMP,
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "kind": F("separation_kind", "text"),
        "effective_date": F("effective_date", "date", sortable=True),
    },
    text=(*EMP_TEXT, "order_no", "reason"),
    sort="-effective_date",
    create=(
        "order_no",
        "order_date",
        "employee_id",
        "separation_kind",
        "effective_date",
        "reason",
        "date_of_death",
        "comments",
    ),
    edit=("order_date", "effective_date", "reason", "date_of_death", "comments"),
    required=("order_date", "employee_id", "separation_kind", "effective_date"),
    actions={
        "issue": Action(perm="approve", set={"status": "issued"}),
        "cancel": Action(
            perm="edit", set={"status": "cancelled"}, ask=("cancel_reason",), required=("cancel_reason",)
        ),
    },
)


R["sup.enc"] = Register(
    resource="superannuation",
    table="leave_encashments",
    source=(
        "SELECT t.*, "
        + EMP
        + ", round(t.days_x100 / 100.0, 2) AS days, round(t.days_x100 / 3000.0, 2) AS months_due,"
        " o.name_en AS paying_office_name_en"
        " FROM hr.leave_encashments t LEFT JOIN hr.offices o ON o.id = t.paying_office_id" + JOIN_EMP
    ),
    fields={**EMP_FIELDS, "status": F("status", "text"), "date": F("encash_date", "date", sortable=True)},
    text=(*EMP_TEXT, "despatch_no"),
    sort="-date",
    create=("employee_id", "encash_date"),
    required=("employee_id", "encash_date"),
    create_call="SELECT hr.propose_leave_encashment(%s, %s)",
    edit=("despatch_no", "despatch_date", "paying_office_id"),
    edit_perm="approve",
    actions={
        "approve": Action(perm="approve", set={"status": "approved"}),
        "pay": Action(
            perm="approve", set={"status": "paid"}, ask=("paid_on", "payment_ref"), required=("paid_on",)
        ),
        "cancel": Action(perm="create", set={"status": "cancelled"}),
    },
)


def _retirement(order: LiteralString) -> Register:
    return Register(
        resource="superannuation",
        table="retirement_cases",
        source=(
            "SELECT t.*, " + EMP + ", o.name_en AS paying_office_name_en"
            " FROM hr.retirement_cases t JOIN hr.offices o ON o.id = t.paying_office_id" + JOIN_EMP
        ),
        fields={
            **EMP_FIELDS,
            "status": F("status", "text"),
            "kind": F("case_kind", "text"),
            "pension_kind": F("pension_kind", "text"),
            "effective_from": F("pension_effective_from", "date", sortable=True),
            "service_to": F("service_to", "date", sortable=True),
        },
        text=(*EMP_TEXT, "gratuity_despatch_no", "pension_despatch_no"),
        sort=order,
        create=("employee_id", "case_kind", "paying_office_id"),
        required=("employee_id", "case_kind", "paying_office_id"),
        create_call="SELECT hr.propose_retirement_case(%s, %s, %s)",
        edit=(
            "gratuity_despatch_no",
            "gratuity_despatch_date",
            "pension_despatch_no",
            "pension_despatch_date",
            "paying_office_id",
            "remarks",
        ),
        actions={
            "recalculate": Action(perm="edit", call="SELECT hr.recalculate_retirement_case(%s)"),
            "approve": Action(perm="approve", set={"status": "approved"}),
            "gratuity_paid": Action(
                perm="approve",
                set={"status": "gratuity_paid"},
                ask=("gratuity_paid_on", "gratuity_payment_ref"),
                required=("gratuity_paid_on",),
            ),
            "cancel": Action(perm="edit", set={"status": "cancelled"}),
        },
    )


R["sup.grat"] = _retirement("-service_to")
R["sup.pen"] = _retirement("-effective_from")

R["sup.bon"] = Register(
    resource="superannuation",
    table="bonus_types",
    source=(
        "SELECT row_number() OVER (ORDER BY v.pay_date DESC, v.employee_no) AS id, v.*, now() AS updated_at,"
        " v.name_en AS employee_name_en FROM hr.v_bonus_list v"
    ),
    fields={
        **EMP_FIELDS,
        "bonus": F("bonus_code", "text"),
        "year": F("fiscal_year", "int", sortable=True),
        "pay_date": F("pay_date", "date", sortable=True),
        "office": F("office_id", "uuid"),
    },
    text=("employee_no", "name_en", "bonus_name_en", "run_no"),
    sort="-pay_date",
)


def _welfare(kinds: LiteralString) -> Register:
    return Register(
        resource="welfare_fund",
        table="welfare_applications",
        source=(
            "SELECT t.*, " + EMP + ", s.name_en AS scheme_name_en, s.scheme_kind,"
            " round(t.gpa_x100 / 100.0, 2) AS gpa"
            " FROM hr.welfare_applications t JOIN hr.welfare_schemes s ON s.id = t.scheme_id"
            + JOIN_EMP
            + " WHERE s.scheme_kind IN ("
            + kinds
            + ")"
        ),
        fields={
            **EMP_FIELDS,
            "status": F("status", "text"),
            "scheme": F("scheme_id", "uuid"),
            "created": F("created_at", "date", sortable=True, timestamp=True),
        },
        text=(*EMP_TEXT, "application_no", "beneficiary_name", "institution"),
        sort="-created",
        create=(
            "application_no",
            "employee_id",
            "scheme_id",
            "beneficiary_name",
            "beneficiary_relation",
            "exam_year",
            "gpa_x100",
            "institution",
            "event_date",
            "amount_poisha",
            "month_from",
            "month_to",
        ),
        edit=(
            "beneficiary_name",
            "beneficiary_relation",
            "exam_year",
            "gpa_x100",
            "institution",
            "event_date",
            "amount_poisha",
            "month_from",
            "month_to",
        ),
        required=("employee_id", "scheme_id", "beneficiary_name", "beneficiary_relation", "amount_poisha"),
        actions={
            "approve": Action(perm="approve", set={"status": "approved"}),
            "reject": Action(
                perm="approve",
                set={"status": "rejected"},
                ask=("reject_reason",),
                required=("reject_reason",),
            ),
            "pay": Action(
                perm="approve", set={"status": "paid"}, ask=("paid_on", "payment_ref"), required=("paid_on",)
            ),
            "close": Action(perm="approve", set={"status": "closed"}),
            "withdraw": Action(perm="edit", set={"status": "withdrawn"}),
        },
    )


R["wel.sch"] = _welfare("'scholarship'")
R["wel.don"] = _welfare("'one_time_donation', 'monthly_donation'")

# --- Loans ------------------------------------------------------------------------------------

R["loan.app"] = Register(
    resource="loans",
    table="loan_applications",
    source=(
        "SELECT t.*, " + EMP + ", lt.name_en AS loan_type_name_en, o.name_en AS office_name_en"
        " FROM hr.loan_applications t JOIN hr.loan_types lt ON lt.id = t.loan_type_id"
        " JOIN hr.offices o ON o.id = t.office_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "type": F("loan_type_id", "uuid"),
        "applied_on": F("applied_on", "date", sortable=True),
    },
    text=(*EMP_TEXT, "application_no"),
    sort="-applied_on",
    create=(
        "application_no",
        "employee_id",
        "loan_type_id",
        "applied_on",
        "designation_id",
        "office_id",
        "date_of_birth",
        "confirmation_date",
        "retirement_date",
        "basic_poisha",
        "ceiling_poisha",
        "requested_amount_poisha",
        "requested_installments",
        "others_text",
    ),
    edit=("requested_amount_poisha", "requested_installments", "others_text"),
    required=(
        "employee_id",
        "loan_type_id",
        "applied_on",
        "requested_amount_poisha",
        "requested_installments",
    ),
    actions={
        "reject": Action(
            perm="approve", set={"status": "rejected"}, ask=("reject_reason",), required=("reject_reason",)
        ),
        "withdraw": Action(perm="edit", set={"status": "withdrawn"}),
    },
)

R["loan.san"] = Register(
    resource="loans",
    table="loans",
    source=(
        "SELECT t.*, " + EMP + ", lt.name_en AS loan_type_name_en, a.application_no,"
        " round(t.interest_bps / 100.0, 2) AS interest_rate, hr.loan_balance(t.id, current_date) AS"
        " balance_poisha"
        " FROM hr.loans t JOIN hr.loan_types lt ON lt.id = t.loan_type_id"
        " JOIN hr.loan_applications a ON a.id = t.application_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "type": F("loan_type_id", "uuid"),
        "sanction_date": F("sanction_date", "date", sortable=True),
    },
    text=(*EMP_TEXT, "loan_no", "application_no"),
    sort="-sanction_date",
    create=(
        "loan_no",
        "application_id",
        "employee_id",
        "loan_type_id",
        "sanction_date",
        "sanctioned_amount_poisha",
        "interest_bps",
        "installments",
        "installment_poisha",
        "first_installment_month",
        "last_installment_month",
        "others_text",
    ),
    edit=(
        "sanction_date",
        "sanctioned_amount_poisha",
        "interest_bps",
        "installments",
        "installment_poisha",
        "first_installment_month",
        "last_installment_month",
        "others_text",
    ),
    required=(
        "application_id",
        "employee_id",
        "loan_type_id",
        "sanction_date",
        "sanctioned_amount_poisha",
        "interest_bps",
        "installments",
    ),
    actions={
        "sanction": Action(perm="approve", set={"status": "sanctioned"}),
        "disburse": Action(
            perm="approve", set={"status": "disbursed"}, ask=("disbursed_on",), required=("disbursed_on",)
        ),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)

R["loan.led"] = Register(
    resource="loans",
    table="loan_ledger",
    source=(
        "SELECT v.entry_id AS id, v.*, v.name AS employee_name_en, l.updated_at"
        " FROM hr.v_loan_statement v JOIN hr.loans l ON l.id = v.loan_id"
    ),
    fields={
        **EMP_FIELDS,
        "loan": F("loan_id", "uuid"),
        "date": F("entry_date", "date", sortable=True),
        "kind": F("entry_kind", "text"),
        "loan_no": F("loan_no", "text", sortable=True),
    },
    text=("loan_no", "employee_no", "name", "details", "reference"),
    sort="-date",
    create=("loan_id", "entry_date", "amount_poisha", "source", "reference"),
    required=("loan_id", "entry_date", "amount_poisha", "source"),
    create_call="SELECT hr.record_loan_repayment(%s, %s, %s, %s, %s)",
)

# --- Salary, TA, tax ----------------------------------------------------------------------------

R["sal.st"] = Register(
    resource="salary_allowances",
    table="pay_run_employees",
    source=(
        "SELECT v.run_employee_id AS id, v.*, v.name_en AS employee_name_en, now() AS updated_at"
        " FROM hr.v_salary_statement v"
    ),
    fields={
        **EMP_FIELDS,
        "run": F("run_id", "uuid"),
        "period": F("period_key", "text", sortable=True),
        "office": F("office_id", "uuid"),
        "status": F("run_status", "text"),
    },
    text=("employee_no", "name_en", "run_no", "account"),
    sort="-period",
)

R["sal.lunch"] = Register(
    resource="salary_allowances",
    table="pay_run_employees",
    source=(
        "SELECT row_number() OVER (ORDER BY v.period_key DESC, v.sl_no) AS id, v.*, v.name_en AS"
        " employee_name_en,"
        " now() AS updated_at FROM hr.v_lunch_subsidy v"
    ),
    fields={
        **EMP_FIELDS,
        "run": F("run_id", "uuid"),
        "period": F("period_key", "text", sortable=True),
        "office": F("office_id", "uuid"),
    },
    text=("employee_no", "name_en", "run_no"),
    sort="-period",
)

R["sal.ta"] = Register(
    resource="salary_allowances",
    table="ta_bills",
    source=(
        "SELECT t.*, " + EMP + ", o.name_en AS office_name_en"
        " FROM hr.ta_bills t JOIN hr.offices o ON o.id = t.office_id" + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "office": F("office_id", "uuid"),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=(*EMP_TEXT, "bill_no", "purpose"),
    sort="-created",
    create=("bill_no", "employee_id", "office_id", "purpose", "comments"),
    edit=("purpose", "comments"),
    required=("employee_id", "office_id", "purpose"),
    actions={
        "submit": Action(perm="edit", set={"status": "submitted"}),
        "check": Action(perm="edit", set={"status": "checked"}),
        "approve": Action(perm="approve", set={"status": "approved"}, ask=("amount_approved_poisha",)),
        "reject": Action(
            perm="approve", set={"status": "rejected"}, ask=("reject_reason",), required=("reject_reason",)
        ),
        "withdraw": Action(perm="edit", set={"status": "withdrawn"}),
    },
)
R["sal.ta.lines"] = Register(
    resource="salary_allowances",
    table="ta_bill_lines",
    source=(
        "SELECT t.* FROM hr.ta_bill_lines t JOIN hr.ta_bills b ON b.id = t.bill_id"
        " JOIN hr.employees e ON e.id = b.employee_id"
    ),
    fields={"parent": F("bill_id", "uuid"), "date": F("journey_date", "date", sortable=True)},
    text=("from_place", "to_place", "remarks"),
    sort="date",
    create=(
        "bill_id",
        "journey_date",
        "from_place",
        "to_place",
        "travel_mode",
        "fare_poisha",
        "da_days_x100",
        "da_rate_poisha",
        "other_poisha",
        "remarks",
    ),
    edit=(
        "journey_date",
        "from_place",
        "to_place",
        "travel_mode",
        "fare_poisha",
        "da_days_x100",
        "da_rate_poisha",
        "other_poisha",
        "remarks",
    ),
    required=("bill_id", "journey_date", "from_place", "to_place", "travel_mode"),
)

R["tax.broad"] = Register(
    resource="income_tax",
    table="tax_computations",
    source=(
        "SELECT row_number() OVER (ORDER BY v.fiscal_year DESC, v.employee_no) AS id, v.*,"
        " v.name_en AS employee_name_en, hr.fiscal_year_label(v.fiscal_year) AS fiscal_year_label,"
        " now() AS updated_at FROM hr.v_tax_broad_sheet v"
    ),
    fields={**EMP_FIELDS, "year": F("fiscal_year", "int", sortable=True)},
    text=("employee_no", "name_en", "designation", "office_name"),
    sort="-year",
)

# --- Disciplinary action (audit registers) --------------------------------------------------------

R["disc.int"] = Register(
    resource="disciplinary_cases",
    table="audit_observations",
    source="SELECT v.observation_id AS id, v.*, now() AS updated_at FROM hr.v_internal_audit_register v",
    fields={
        "office": F("office_id", "uuid"),
        "status": F("status", "text"),
        "received": F("report_received_on", "date", sortable=True),
        "part": F("icc_part", "text"),
    },
    text=("audit_no", "office_name", "title", "para_no"),
    sort="-received",
)
R["disc.p1"] = Register(
    resource="disciplinary_cases",
    table="audit_observations",
    source="SELECT v.observation_id AS id, v.*, now() AS updated_at FROM hr.v_part1_special_objections v",
    fields={
        "branch": F("branch_id", "uuid"),
        "status": F("status", "text"),
        "received": F("report_received_on", "date", sortable=True),
        "employee": F("employee_id", "uuid"),
    },
    text=("audit_no", "branch_name", "title", "employee_name_en", "para_no"),
    sort="-received",
)
R["disc.bb"] = Register(
    resource="disciplinary_cases",
    table="audits",
    source=(
        "SELECT t.*, o.name_en AS office_name_en,"
        " (SELECT count(*) FROM hr.audit_observations x WHERE x.audit_id = t.id) AS para_count,"
        " (SELECT count(*) FROM hr.audit_observations x WHERE x.audit_id = t.id"
        "   AND x.status NOT IN ('settled', 'closed_no_objection', 'dropped')) AS unsettled_count"
        " FROM hr.audits t JOIN hr.offices o ON o.id = t.audited_office_id WHERE t.audit_kind ="
        " 'bangladesh_bank'"
    ),
    fields={
        "office": F("audited_office_id", "uuid"),
        "status": F("status", "text"),
        "received": F("report_received_on", "date", sortable=True),
        "year": F("fiscal_year", "int"),
    },
    text=("audit_no", "office_name_en", "remarks"),
    sort="-received",
    create=(
        "audit_no",
        "audited_office_id",
        "auditor_text",
        "period_from",
        "period_to",
        "report_received_on",
        "fiscal_year",
        "remarks",
    ),
    create_fixed={"audit_kind": "bangladesh_bank"},
    edit=("auditor_text", "period_from", "period_to", "report_received_on", "remarks"),
    required=(
        "audit_no",
        "audited_office_id",
        "period_from",
        "period_to",
        "report_received_on",
        "fiscal_year",
    ),
    actions={"close": Action(perm="approve", set={"status": "closed"})},
)
R["disc.ca"] = Register(
    resource="disciplinary_cases",
    table="audit_observations",
    source="SELECT v.observation_id AS id, v.*, now() AS updated_at FROM hr.v_commercial_audit_register v",
    fields={
        "office": F("office_id", "uuid"),
        "status": F("status", "text"),
        "received": F("report_received_on", "date", sortable=True),
    },
    text=("audit_no", "office_name", "title", "para_no", "description"),
    sort="-received",
)
R["disc.ret"] = Register(
    resource="disciplinary_cases",
    table="audit_observations",
    source=(
        "SELECT row_number() OVER (ORDER BY v.office_name, v.employee_no) AS id, v.*,"
        " now() AS updated_at FROM hr.v_retired_liabilities v"
    ),
    fields={
        **EMP_FIELDS,
        "office": F("office_id", "uuid"),
        "source": F("source", "text"),
        "outstanding": F("outstanding_poisha", "money", sortable=True),
    },
    text=("employee_no", "employee_name_en", "office_name", "title", "para_no"),
    sort="-outstanding",
)

# Audits of every kind (used by the Audit Observation Register to pick an audit).
R["comp.audits"] = Register(
    resource="audit_observations",
    table="audits",
    source=(
        "SELECT t.*, o.name_en AS office_name_en FROM hr.audits t JOIN hr.offices o ON o.id ="
        " t.audited_office_id"
    ),
    fields={
        "kind": F("audit_kind", "text"),
        "office": F("audited_office_id", "uuid"),
        "status": F("status", "text"),
        "received": F("report_received_on", "date", sortable=True),
    },
    text=("audit_no", "office_name_en", "auditor_text"),
    sort="-received",
    create=(
        "audit_no",
        "audit_kind",
        "audited_office_id",
        "auditor_office_id",
        "auditor_text",
        "period_from",
        "period_to",
        "report_received_on",
        "fiscal_year",
        "remarks",
    ),
    edit=("auditor_text", "period_from", "period_to", "report_received_on", "remarks"),
    required=(
        "audit_no",
        "audit_kind",
        "audited_office_id",
        "period_from",
        "period_to",
        "report_received_on",
        "fiscal_year",
    ),
    actions={"close": Action(perm="approve", set={"status": "closed"})},
)

# --- Special pages: 3+ years at one place and the manpower statement --------------------------

R["trf.stay3"] = Register(
    resource="transfers",
    table="employee_postings",
    source=(
        "SELECT s.employee_id AS id, s.*, s.name_en AS employee_name_en,"
        " round((current_date - s.stay_since) / 365.25, 1) AS stay_years, now() AS updated_at,"
        " hr.param('long_stay_years', current_date)::int AS threshold_years"
        " FROM hr.long_stay_employees(current_date, hr.param('long_stay_years', current_date)::int) s"
    ),
    fields={
        "employee_no": F("employee_no", "text", sortable=True),
        "employee_name": F("name_en", "text", sortable=True),
        "since": F("stay_since", "date", sortable=True),
    },
    text=("employee_no", "name_en", "designation", "office"),
    sort="since",
)
R["man.sen"] = Register(
    resource="employee_records",
    table="employees",
    source=(
        "SELECT row_number() OVER (ORDER BY v.seniority_rank) AS id, v.*, now() AS updated_at"
        " FROM hr.v_seniority_list v"
    ),
    fields={"rank": F("seniority_rank", "int", sortable=True), "name": F("name_en", "text", sortable=True)},
    text=("name_en", "designation_name_en", "office_name_en"),
    sort="rank",
)
R["man.post"] = Register(
    resource="employee_records",
    table="employees",
    source=(
        "SELECT row_number() OVER (ORDER BY v.post_name_en, v.office_name_en, v.name_en) AS id, v.*,"
        " now() AS updated_at FROM hr.v_post_wise_statement v"
    ),
    fields={"post": F("post_name_en", "text", sortable=True), "name": F("name_en", "text", sortable=True)},
    text=("post_name_en", "name_en", "designation_name_en", "office_name_en"),
    sort="post",
)
# Age wise statement (spec Manpower c): every employed person, oldest first.
R["man.age"] = Register(
    resource="employee_records",
    table="employees",
    source=(
        "SELECT row_number() OVER (ORDER BY v.date_of_birth, v.name_en) AS id, v.*, now() AS updated_at"
        " FROM hr.v_seniority_list v"
    ),
    fields={"dob": F("date_of_birth", "date", sortable=True), "name": F("name_en", "text", sortable=True)},
    text=("name_en", "designation_name_en", "office_name_en"),
    sort="dob",
)
R["man.pt"] = Register(
    resource="employee_records",
    table="employees",
    source=(
        "SELECT v.posting_id AS id, v.*, round(v.duration_days / 365.25, 1) AS tenure_years, now() AS"
        " updated_at"
        " FROM hr.v_tenure_sheet v WHERE v.effective_to IS NULL AND v.duration_days >= 730"
    ),
    fields={
        "employee": F("employee_id", "uuid"),
        "name": F("name_en", "text", sortable=True),
        "since": F("effective_from", "date", sortable=True),
    },
    text=("employee_no", "name_en", "office_name_en", "designation_name_en"),
    sort="since",
)

# --- GAP-03 / GAP-05: discipline, PF liens and interest, medical eligibility (spec 903) ---------------

R["disc.cs"] = Register(
    resource="disciplinary_cases",
    table="charge_sheets",
    source=(
        "SELECT t.*, " + EMP + ", io.name_en AS inquiry_officer_name_en"
        " FROM hr.charge_sheets t"
        " LEFT JOIN hr.employee_names io ON io.employee_id = t.inquiry_officer_id AND io.effective_to IS NULL"
        + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "source": F("source", "text"),
        "order_date": F("order_date", "date", sortable=True),
    },
    text=(*EMP_TEXT, "order_no", "allegations", "source_ref"),
    sort="-order_date",
    create=(
        "order_no",
        "order_date",
        "employee_id",
        "allegations",
        "source",
        "source_ref",
        "reply_due_date",
        "comments",
        "observation_id",
    ),
    edit=("order_date", "allegations", "source_ref", "reply_due_date", "comments"),
    required=("order_date", "employee_id", "allegations", "source"),
    actions={
        "issue": Action(perm="approve", set={"status": "issued"}),
        "reply": Action(
            perm="edit",
            set={"status": "reply_received"},
            ask=("reply_received_on",),
            required=("reply_received_on",),
        ),
        "inquiry": Action(
            perm="edit",
            set={"status": "under_inquiry"},
            ask=("inquiry_officer_id",),
            required=("inquiry_officer_id",),
        ),
        "decide": Action(
            perm="approve",
            set={"status": "decided"},
            ask=("decision", "decision_on", "decision_order_no", "inquiry_report_on"),
            required=("decision", "decision_on", "decision_order_no"),
        ),
        "cancel": Action(
            perm="edit", set={"status": "cancelled"}, ask=("cancel_reason",), required=("cancel_reason",)
        ),
    },
)
R["disc.sc"] = Register(
    resource="audit_observations",
    table="show_causes",
    source=(
        "SELECT t.*, t.to_employee_id AS employee_id, "
        + EMP.replace("t.employee_id", "t.to_employee_id")
        + ","
        " o.name_en AS to_office_name_en, ob.title AS observation_title"
        " FROM hr.show_causes t LEFT JOIN hr.offices o ON o.id = t.to_office_id"
        " LEFT JOIN hr.audit_observations ob ON ob.id = t.observation_id"
        " LEFT JOIN hr.employees e ON e.id = t.to_employee_id"
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "observation": F("observation_id", "uuid"),
        "issue_date": F("issue_date", "date", sortable=True),
    },
    text=("show_cause_no", "subject", "details", "employee_name_en", "to_office_name_en"),
    sort="-issue_date",
    create=(
        "show_cause_no",
        "observation_id",
        "to_employee_id",
        "to_office_id",
        "subject",
        "details",
    ),
    edit=("subject", "details"),
    required=("subject", "details"),
    actions={
        "issue": Action(
            perm="approve",
            set={"status": "issued"},
            ask=("issue_date", "reply_due_date"),
            required=("reply_due_date",),
        ),
        "reply": Action(
            perm="edit",
            set={"status": "replied"},
            ask=("reply_text", "reply_received_on"),
            required=("reply_text", "reply_received_on"),
        ),
        "decide": Action(
            perm="approve",
            set={"status": "decided"},
            ask=("decision", "decision_note"),
            required=("decision",),
        ),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)
R["disc.susp"] = Register(
    resource="disciplinary_cases",
    table="suspensions",
    source=(
        "SELECT t.*, round(t.subsistence_bps / 100.0, 2) AS subsistence_pct, "
        + EMP
        + " FROM hr.suspensions t"
        + JOIN_EMP
    ),
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "effective_from": F("effective_from", "date", sortable=True),
    },
    text=(*EMP_TEXT, "order_no", "reason"),
    sort="-effective_from",
    create=(
        "order_no",
        "order_date",
        "employee_id",
        "charge_sheet_id",
        "reason",
        "effective_from",
        "subsistence_bps",
        "comments",
    ),
    edit=("order_date", "reason", "effective_from", "subsistence_bps", "comments"),
    required=("order_date", "employee_id", "reason", "effective_from"),
    actions={
        "issue": Action(perm="approve", set={"status": "issued"}),
        "revoke": Action(
            perm="approve",
            set={"status": "revoked"},
            ask=("revoke_order_no", "revoked_on", "revoke_outcome"),
            required=("revoked_on", "revoke_outcome"),
        ),
        "cancel": Action(
            perm="edit", set={"status": "cancelled"}, ask=("cancel_reason",), required=("cancel_reason",)
        ),
    },
)
R["disc.pun"] = Register(
    resource="disciplinary_cases",
    table="punishments",
    source="SELECT t.*, " + EMP + " FROM hr.punishments t" + JOIN_EMP,
    fields={
        **EMP_FIELDS,
        "status": F("status", "text"),
        "kind": F("punishment_kind", "text"),
        "effective_from": F("effective_from", "date", sortable=True),
    },
    text=(*EMP_TEXT, "order_no", "details"),
    sort="-effective_from",
    create=(
        "order_no",
        "order_date",
        "employee_id",
        "charge_sheet_id",
        "punishment_kind",
        "severity",
        "effective_from",
        "effective_to",
        "increments_withheld",
        "recovery_amount_poisha",
        "details",
        "comments",
    ),
    edit=(
        "order_date",
        "severity",
        "effective_from",
        "effective_to",
        "increments_withheld",
        "recovery_amount_poisha",
        "details",
        "comments",
    ),
    required=("order_date", "employee_id", "punishment_kind", "effective_from"),
    actions={
        "issue": Action(perm="approve", set={"status": "issued"}),
        "cancel": Action(
            perm="edit", set={"status": "cancelled"}, ask=("cancel_reason",), required=("cancel_reason",)
        ),
    },
)
R["pf.lien"] = Register(
    resource="provident_fund",
    table="pf_liens",
    source=(
        "SELECT t.*, a.index_no, a.employee_id, "
        + EMP.replace("t.employee_id", "a.employee_id")
        + " FROM hr.pf_liens t JOIN hr.pf_accounts a ON a.id = t.account_id"
        " JOIN hr.employees e ON e.id = a.employee_id"
    ),
    fields={
        **EMP_FIELDS,
        "account": F("account_id", "uuid"),
        "marked_on": F("marked_on", "date", sortable=True),
        "released": F("released_on", "date"),
    },
    text=(*EMP_TEXT, "index_no", "reason"),
    sort="-marked_on",
    create=("account_id", "amount_poisha", "reason", "marked_on"),
    edit=("amount_poisha", "reason"),
    required=("account_id", "amount_poisha", "reason", "marked_on"),
    actions={"release": Action(perm="approve", ask=("released_on",), required=("released_on",))},
)
R["pf.int"] = Register(
    resource="provident_fund",
    table="pf_interest_runs",
    source=(
        "SELECT t.*, hr.fiscal_year_label(t.fiscal_year) AS fiscal_year_label,"
        " (SELECT count(*) FROM hr.pf_interest_lines l WHERE l.run_id = t.id) AS line_count"
        " FROM hr.pf_interest_runs t"
    ),
    fields={"year": F("fiscal_year", "int", sortable=True), "status": F("status", "text")},
    text=(),
    sort="-year",
    create=("fiscal_year", "balance_rate_bps", "jul_dec_rate_bps", "jan_jun_rate_bps"),
    edit=("balance_rate_bps", "jul_dec_rate_bps", "jan_jun_rate_bps"),
    required=("fiscal_year", "balance_rate_bps", "jul_dec_rate_bps", "jan_jun_rate_bps"),
    actions={
        "calculate": Action(perm="edit", call="SELECT hr.calculate_pf_interest(%s)"),
        "post": Action(perm="approve", set={"status": "posted"}),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)
R["med.elig"] = Register(
    resource="medical_claims",
    table="medical_eligibility_rules",
    source=(
        "SELECT t.*, ct.name_en AS claim_type_name_en, round(t.reimburse_bps / 100.0, 2) AS reimburse_pct"
        " FROM hr.medical_eligibility_rules t JOIN hr.medical_claim_types ct ON ct.id = t.claim_type_id"
    ),
    fields={
        "type": F("claim_type_id", "uuid"),
        "parent": F("claim_type_id", "uuid"),
        "effective_from": F("effective_from", "date", sortable=True),
        "grade_from": F("grade_from", "int", sortable=True),
    },
    text=("claim_type_name_en", "remarks"),
    sort="grade_from",
    create=(
        "claim_type_id",
        "grade_from",
        "grade_to",
        "covers",
        "reimburse_bps",
        "max_per_claim_poisha",
        "max_per_year_poisha",
        "max_claims_per_year",
        "min_service_months",
        "effective_from",
        "effective_to",
        "remarks",
    ),
    edit=(
        "grade_from",
        "grade_to",
        "covers",
        "reimburse_bps",
        "max_per_claim_poisha",
        "max_per_year_poisha",
        "max_claims_per_year",
        "min_service_months",
        "effective_to",
        "remarks",
    ),
    required=("claim_type_id", "grade_from", "grade_to", "covers", "reimburse_bps", "effective_from"),
)

R["comp.comp.persons"] = Register(
    resource="audit_observations",
    table="observation_persons",
    source="SELECT t.*, " + EMP + " FROM hr.observation_persons t" + JOIN_EMP,
    fields={**EMP_FIELDS, "parent": F("observation_id", "uuid"), "role": F("person_role", "text")},
    text=EMP_TEXT,
    sort="employee_no",
    create=(
        "observation_id",
        "employee_id",
        "person_role",
        "liability_amount_poisha",
        "liability_recovered_poisha",
        "remarks",
    ),
    edit=("person_role", "liability_amount_poisha", "liability_recovered_poisha", "remarks"),
    required=("observation_id", "employee_id", "person_role"),
)

# --- GAP-04: training batches, nominations, order / release / completion, feedback (spec 904) ----------

R["train.batch"] = Register(
    resource="training",
    table="training_batches",
    source=(
        "SELECT t.*, c.title_en AS course_title_en, c.trainee_level, i.name_en AS institute_name_en,"
        " i.address AS institute_address, cn.name_en AS coordinator_name_en,"
        " (SELECT count(*) FROM hr.training_nominations n WHERE n.batch_id = t.id"
        "   AND n.status IN ('confirmed', 'released', 'attended', 'completed')) AS confirmed_count"
        " FROM hr.training_batches t JOIN hr.training_courses c ON c.id = t.course_id"
        " JOIN hr.training_institutes i ON i.id = t.institute_id"
        " LEFT JOIN hr.employee_names cn ON cn.employee_id = t.coordinator_employee_id AND cn.effective_to"
        " IS NULL"
    ),
    fields={
        "status": F("status", "text"),
        "course": F("course_id", "uuid"),
        "start_date": F("start_date", "date", sortable=True),
        "code": F("batch_code", "text", sortable=True),
    },
    text=("batch_code", "course_title_en", "institute_name_en", "venue", "order_no"),
    sort="-start_date",
    create=(
        "batch_code",
        "course_id",
        "calendar_item_id",
        "institute_id",
        "venue",
        "delivery",
        "start_date",
        "end_date",
        "capacity",
        "coordinator_employee_id",
    ),
    edit=(
        "institute_id",
        "venue",
        "delivery",
        "start_date",
        "end_date",
        "capacity",
        "coordinator_employee_id",
    ),
    required=("batch_code", "course_id", "institute_id", "delivery", "start_date", "end_date", "capacity"),
    actions={
        "open": Action(perm="edit", set={"status": "nominations_open"}),
        "order": Action(perm="approve", set={"status": "ordered"}, ask=("order_no", "order_date")),
        "run": Action(perm="edit", set={"status": "running"}),
        "complete": Action(perm="edit", set={"status": "completed"}),
        "cancel": Action(perm="edit", set={"status": "cancelled"}),
    },
)
R["train.batch.noms"] = Register(
    resource="training",
    table="training_nominations",
    source=(
        "SELECT t.*, " + EMP + ", o.name_en AS office_name_en, d.short_name AS nominee_designation"
        " FROM hr.training_nominations t JOIN hr.offices o ON o.id = t.office_id"
        " JOIN hr.designations d ON d.id = t.designation_id" + JOIN_EMP
    ),
    fields={**EMP_FIELDS, "parent": F("batch_id", "uuid"), "status": F("status", "text")},
    text=EMP_TEXT,
    sort="employee_no",
    create=("batch_id", "employee_id", "requisition_id", "remarks"),
    edit=("remarks",),
    required=("batch_id", "employee_id"),
    actions={
        "confirm": Action(
            perm="approve", set={"status": "confirmed"}, ask=("repeat_override_reason", "remarks")
        ),
        "reject": Action(perm="approve", set={"status": "rejected"}, ask=("remarks",)),
        "release": Action(
            perm="edit", set={"status": "released"}, ask=("release_date",), required=("release_date",)
        ),
        "attended": Action(perm="edit", set={"status": "attended"}),
        "absent": Action(perm="edit", set={"status": "absent"}, ask=("remarks",)),
        "complete": Action(
            perm="edit",
            set={"status": "completed"},
            ask=("completed_on", "certificate_no", "result_text"),
            required=("completed_on",),
        ),
        "withdraw": Action(perm="edit", set={"status": "withdrawn"}, ask=("remarks",)),
    },
)
R["train.fb"] = Register(
    resource="training",
    table="training_feedback",
    source=(
        "SELECT t.*, round(t.rating_x100 / 100.0, 2) AS rating, n.employee_id, b.batch_code,"
        " c.title_en AS course_title_en, "
        + EMP.replace("t.employee_id", "n.employee_id")
        + " FROM hr.training_feedback t JOIN hr.training_nominations n ON n.id = t.nomination_id"
        " JOIN hr.training_batches b ON b.id = n.batch_id JOIN hr.training_courses c ON c.id = b.course_id"
        " JOIN hr.employees e ON e.id = n.employee_id"
    ),
    fields={
        **EMP_FIELDS,
        "kind": F("feedback_kind", "text"),
        "batch": F("batch_code", "text", sortable=True),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=(*EMP_TEXT, "course_title_en", "batch_code", "comments"),
    sort="-created",
    create=("nomination_id", "feedback_kind", "rating_x100", "comments"),
    create_fixed={},
    required=("nomination_id", "feedback_kind", "rating_x100"),
)

# --- Payroll page, Tax slabs tab (spec 39 frontend; slabs of database step 22) ---------------

R["tax.slabs"] = Register(
    resource="income_tax",
    table="tax_slabs",
    source="SELECT t.* FROM hr.tax_slabs t",
    fields={
        "year": F("fiscal_year", "int", sortable=True),
        "category": F("taxpayer_category", "text", sortable=True),
        "order": F("slab_order", "int", sortable=True),
    },
    text=("taxpayer_category",),
    sort="-year,category,order",
    create=("fiscal_year", "taxpayer_category", "slab_order", "slab_width_poisha", "rate_bps"),
    edit=("slab_width_poisha", "rate_bps"),
    required=("fiscal_year", "taxpayer_category", "slab_order", "rate_bps"),
)

# --- Design conformance: funds, loans, superannuation, welfare, salary --------------------
# The design's forms (HRMS_TECHNICAL.html) ask for fewer values than the tables need; the
# rest is worked out here (create_defaults) or by small database functions (migration 042).

CUR_OFFICE: LiteralString = (
    "(SELECT p.office_id FROM hr.employee_postings p WHERE p.employee_id = %(employee_id)s"
    " AND p.effective_from <= current_date AND (p.effective_to IS NULL OR current_date < p.effective_to))"
)
CUR_DESIG: LiteralString = (
    "(SELECT p.designation_id FROM hr.employee_postings p WHERE p.employee_id = %(employee_id)s"
    " AND p.effective_from <= current_date AND (p.effective_to IS NULL OR current_date < p.effective_to))"
)
EMP_NAME_OF: LiteralString = (
    "(SELECT n.name_en FROM hr.employee_names n WHERE n.employee_id = %(employee_id)s"
    " AND n.effective_to IS NULL ORDER BY n.effective_from DESC LIMIT 1)"
)

R["pf.idx"] = replace(
    R["pf.idx"],
    source=(
        "SELECT t.*, " + EMP + ", o.name_en AS first_posting_office_name_en,"
        " nm.father_name_en, coalesce(nm.mother_name_en, nm.spouse_name_en) AS mother_name_en,"
        " e.date_of_birth, e.joining_date, hd.name_en AS home_district_name_en"
        " FROM hr.pf_accounts t JOIN hr.offices o ON o.id = t.first_posting_office_id"
        + JOIN_EMP
        + " LEFT JOIN hr.employee_names nm ON nm.employee_id = t.employee_id AND nm.effective_to IS NULL"
        " LEFT JOIN hr.geo_districts hd ON hd.id = e.home_district_id"
    ),
    create=("employee_id", "index_no", "first_posting_office_id", "opened_on", "remarks"),
    edit=("remarks",),
    create_defaults={
        "alphabet": "SELECT upper(left(regexp_replace(%(index_no)s, '[^A-Za-z]', '', 'g'), 1))",
        "opened_on": "SELECT current_date",
        "first_posting_office_id": (
            "SELECT p.office_id FROM hr.employee_postings p WHERE p.employee_id = %(employee_id)s"
            " ORDER BY p.effective_from LIMIT 1"
        ),
    },
    default_messages={"alphabet": "The Index No. must start with the alphabet, e.g. R-1024."},
)

_LINE_STEP: LiteralString = "SELECT hr.pf_chart_line_step(%s, "
R["pf.chart"] = Register(
    resource="provident_fund",
    table="pf_chart_lines",
    # Design: one row per member (spec 15 b); the office's half-year chart is found or opened.
    source=(
        "SELECT t.*, c.half_key, right(c.half_key, 2) AS period, c.status, c.office_id, c.return_note,"
        " o.name_en AS office_name_en, a.index_no, a.employee_id, "
        + EMP.replace("t.employee_id", "a.employee_id")
        + " FROM hr.pf_chart_lines t JOIN hr.pf_charts c ON c.id = t.chart_id"
        " JOIN hr.offices o ON o.id = c.office_id JOIN hr.pf_accounts a ON a.id = t.account_id"
        " JOIN hr.employees e ON e.id = a.employee_id"
    ),
    fields={
        **EMP_FIELDS,
        "index_no": F("index_no", "text", sortable=True),
        "status": F("status", "text"),
        "half": F("half_key", "text", sortable=True),
        "office": F("office_id", "uuid"),
    },
    text=(*EMP_TEXT, "index_no"),
    sort="-half",
    create=(
        "account_id",
        "period",
        "basic_poisha",
        "rate_bps",
        "current_poisha",
        "arrear_poisha",
        "advance_poisha",
        "advance_recovery_poisha",
        "comments",
    ),
    edit=(
        "basic_poisha",
        "rate_bps",
        "current_poisha",
        "arrear_poisha",
        "advance_poisha",
        "advance_recovery_poisha",
        "comments",
    ),
    required=("account_id", "period", "basic_poisha", "rate_bps"),
    create_call=(
        "SELECT hr.add_design_pf_chart_line(%s, %s, %s::bigint, %s::integer, %s::bigint, %s::bigint,"
        " %s::bigint, %s::bigint, %s)"
    ),
    actions={
        "submit": Action(perm="edit", call=_LINE_STEP + "'submitted')"),
        "post": Action(perm="approve", call=_LINE_STEP + "'posted')"),
        "return": Action(
            perm="approve",
            call=_LINE_STEP + "'returned', %s)",
            ask=("return_note",),
            required=("return_note",),
        ),
    },
)

R["pf.ledger"] = replace(
    R["pf.ledger"],
    source=R["pf.ledger"].source.replace(
        " FROM hr.v_pf_ledger v",
        ", CASE WHEN EXISTS (SELECT 1 FROM hr.pf_liens l WHERE l.account_id = v.account_id"
        " AND l.released_on IS NULL) THEN 'Yes' ELSE 'No' END AS lien_mark FROM hr.v_pf_ledger v",
    ),
)

R["adv.adv"] = replace(
    R["adv.adv"],
    create_defaults={"applied_on": "SELECT current_date", "purpose": "SELECT 'Advance against PF'"},
)

R["grant.g"] = replace(
    R["grant.g"],
    source=(
        R["grant.g"].source.replace(
            " FROM hr.pf_final_settlements t",
            ", po.name_en AS paying_office_name_en FROM hr.pf_final_settlements t"
            " LEFT JOIN hr.offices po ON po.id = t.paying_office_id",
        )
    ),
    create=("account_id", "settlement_date", "paying_office_id", "comments"),
    required=("account_id",),
    create_call="SELECT hr.add_design_pf_grant(%s, %s::date, %s, %s)",
)

R["loan.app"] = replace(
    R["loan.app"],
    create_defaults={
        "applied_on": "SELECT current_date",
        "requested_installments": "SELECT max_installments FROM hr.loan_types WHERE id = %(loan_type_id)s",
    },
)

R["loan.san"] = replace(
    R["loan.san"],
    create_defaults={
        "application_id": (
            "SELECT a.id FROM hr.loan_applications a WHERE a.employee_id = %(employee_id)s"
            " AND a.status = 'submitted'"
            " AND (%(loan_type_id)s::uuid IS NULL OR a.loan_type_id = %(loan_type_id)s)"
            " ORDER BY a.applied_on DESC LIMIT 1"
        ),
        "loan_type_id": "SELECT loan_type_id FROM hr.loan_applications WHERE id = %(application_id)s",
        "interest_bps": "SELECT default_interest_bps FROM hr.loan_types WHERE id = %(loan_type_id)s",
        "installments": (
            "SELECT requested_installments FROM hr.loan_applications WHERE id = %(application_id)s"
        ),
        # Repayment starts the month after the sanction; equal installments (rounded up).
        "first_installment_month": (
            "SELECT (date_trunc('month', %(sanction_date)s::date) + interval '1 month')::date"
        ),
        "last_installment_month": (
            "SELECT (%(first_installment_month)s::date"
            " + make_interval(months => %(installments)s::int - 1))::date"
        ),
        "installment_poisha": (
            "SELECT ceil(%(sanctioned_amount_poisha)s::numeric / %(installments)s::int)::bigint"
        ),
    },
    default_messages={"application_id": "The employee has no submitted loan application to sanction."},
)

R["loan.led"] = replace(
    R["loan.led"],
    create=("employee_id", "loan_id", "entry_date", "amount_poisha", "source", "reference"),
    create_virtual=("employee_id",),
    required=("loan_id", "entry_date", "amount_poisha", "source"),
    create_defaults={
        "loan_id": (
            "SELECT l.id FROM hr.loans l WHERE l.employee_id = %(employee_id)s AND l.status = 'disbursed'"
            " ORDER BY l.sanction_date DESC LIMIT 1"
        ),
        "source": "SELECT 'cash'",
    },
    default_messages={"loan_id": "The employee has no disbursed loan to repay."},
)

R["sup.prl"] = replace(
    R["sup.prl"],
    source=(
        R["sup.prl"].source.replace(
            " FROM hr.prl_sanctions t",
            ", (SELECT n.father_name_en FROM hr.employee_names n WHERE n.employee_id = t.employee_id"
            " AND n.effective_to IS NULL ORDER BY n.effective_from DESC LIMIT 1) AS father_name_en,"
            " to_char(t.prl_from, 'DD-Mon-YYYY') || ' to ' || to_char(t.prl_to, 'DD-Mon-YYYY') AS prl_period"
            " FROM hr.prl_sanctions t",
        )
    ),
    create_defaults={
        "despatch_date": "SELECT current_date",
        "prl_from": "SELECT prl_start_date FROM hr.employees WHERE id = %(employee_id)s",
        "prl_to": "SELECT retirement_date FROM hr.employees WHERE id = %(employee_id)s",
        "last_designation_id": "SELECT " + CUR_DESIG,
        "last_office_id": "SELECT " + CUR_OFFICE,
    },
)

R["sup.enc"] = replace(
    R["sup.enc"],
    create=("employee_id", "despatch_no"),
    required=("employee_id",),
    create_call="SELECT hr.add_design_leave_encashment(%s, %s)",
)

R["sup.grat"] = replace(
    R["sup.grat"],
    create=("employee_id", "paying_office_id", "despatch_no"),
    required=("employee_id", "paying_office_id"),
    create_call="SELECT hr.add_design_retirement_case(%s, %s, %s, 'gratuity')",
)
R["sup.pen"] = replace(
    R["sup.pen"],
    create=("employee_id", "paying_office_id", "despatch_no", "pension_kind"),
    required=("employee_id", "paying_office_id"),
    create_call="SELECT hr.add_design_retirement_case(%s, %s, %s, 'pension', %s)",
)

for _key, _relation, _name in (
    ("wel.sch", "SELECT 'other'", None),
    ("wel.don", "SELECT 'self'", "SELECT " + EMP_NAME_OF),
):
    _defaults: dict[str, LiteralString] = {"beneficiary_relation": _relation}
    if _name:
        _defaults["beneficiary_name"] = _name
        # Design "Effective Date" is optional: today; a monthly donation runs from that
        # month for the scheme's maximum months.
        _defaults["event_date"] = "SELECT current_date"
        _defaults["month_from"] = (
            "SELECT date_trunc('month', %(event_date)s::date)::date FROM hr.welfare_schemes"
            " WHERE id = %(scheme_id)s AND scheme_kind = 'monthly_donation'"
        )
        _defaults["month_to"] = (
            "SELECT (%(month_from)s::date + make_interval(months => max_months - 1))::date"
            " FROM hr.welfare_schemes WHERE id = %(scheme_id)s AND scheme_kind = 'monthly_donation'"
        )
    R[_key] = replace(
        R[_key],
        create=(*R[_key].create, "comments"),
        edit=(*R[_key].edit, "comments"),
        create_defaults=_defaults,
    )

# Design: one Amount Claimed; the bill gets one summary line (migration 044).
R["sal.ta"] = replace(
    R["sal.ta"],
    create=("employee_id", "office_id", "purpose", "comments", "amount_claimed_poisha"),
    required=("employee_id", "office_id", "amount_claimed_poisha"),
    create_defaults={"purpose": "SELECT 'T.A. bill'", "office_id": "SELECT " + CUR_OFFICE},
    create_call="SELECT hr.add_design_ta_bill(%s, %s, %s, %s, %s::bigint)",
)

# --- Design conformance: complaint / audit / disciplinary registers (migration 044) -----
# The design enters each register's paras directly against a branch (source_kind
# 'audit_register', register_kind = the screen). Paras of audit reports entered before
# (audit_para) still show on the internal / commercial / part-1 registers.

_OBS_UPDATED: LiteralString = " JOIN hr.audit_observations o ON o.id = v.observation_id"
_TITLE_OF: LiteralString = "SELECT left(split_part(btrim(%(description)s), E'\\n', 1), 200)"
_SAME_OFFICE: LiteralString = "SELECT %(concerned_office_id)s::uuid"


def _design_entry(kind: str, raised_by: str, **extra: Any) -> dict[str, Any]:
    fixed: dict[str, Any] = {
        "source_kind": "audit_register",
        "register_kind": kind,
        "raised_by_kind": raised_by,
    }
    fixed.update(extra)
    return fixed


R["comp.comp"] = replace(
    R["comp.comp"],
    source=(
        "SELECT t.*, a.audit_no, a.audit_kind, ro.name_en AS raised_by_office_name_en,"
        " co.name_en AS concerned_office_name_en,"
        " coalesce(t.icc_part, t.proposed_part) AS classification,"
        " coalesce(t.received_on, t.created_at::date) AS date_received,"
        " CASE WHEN t.status IN ('settled', 'closed_no_objection', 'dropped') THEN 'Settled'"
        " WHEN t.status = 'reply_received' THEN 'Reply received' ELSE 'Open' END AS design_status,"
        " pe.employee_id, pe.employee_name_en"
        " FROM hr.audit_observations t LEFT JOIN hr.audits a ON a.id = t.audit_id"
        " JOIN hr.offices ro ON ro.id = t.raised_by_office_id"
        " JOIN hr.offices co ON co.id = t.concerned_office_id"
        " LEFT JOIN LATERAL (SELECT p.employee_id, n.name_en AS employee_name_en"
        "   FROM hr.observation_persons p LEFT JOIN hr.employee_names n ON n.employee_id = p.employee_id"
        "   AND n.effective_to IS NULL WHERE p.observation_id = t.id"
        "   ORDER BY p.created_at LIMIT 1) pe ON true"
        " WHERE t.register_kind IS NULL"
    ),
    fields={
        "status": F("status", "text"),
        "source": F("source_kind", "text"),
        "part": F("classification", "text"),
        "raised_by": F("raised_by_kind", "text"),
        "office": F("concerned_office_id", "uuid"),
        "employee_name": F("employee_name_en", "text"),
        "received": F("date_received", "date", sortable=True),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text=("title", "description", "para_no", "audit_no", "concerned_office_name_en", "employee_name_en"),
    create=(
        "raised_by_kind",
        "concerned_office_id",
        "employee_id",
        "proposed_part",
        "received_on",
        "description",
        "comments",
    ),
    required=("raised_by_kind", "proposed_part", "description"),
    create_call="SELECT hr.add_design_observation(%s, %s, %s, %s, %s::date, %s, %s)",
    edit=("received_on", "description", "comments"),
    actions={
        **R["comp.comp"].actions,
        # The checker confirms (or changes) the proposed classification.
        "classify": Action(
            perm="approve",
            call=(
                "WITH x AS (SELECT %s::uuid AS id, %s::text AS part)"
                " UPDATE hr.audit_observations o SET status = 'classified',"
                " icc_part = coalesce(x.part, o.proposed_part) FROM x WHERE o.id = x.id"
            ),
            ask=("icc_part",),
        ),
    },
)

_RESPOND = Action(
    perm="edit",
    call=(
        "INSERT INTO hr.observation_responses (observation_id, response_level, response_text, responded_on)"
        " VALUES (%s, %s, %s, current_date)"
    ),
    ask=("response_level", "response_text"),
    required=("response_level", "response_text"),
)

R["disc.int"] = replace(
    R["disc.int"],
    source=(
        "SELECT v.observation_id AS id, v.*, o.updated_at, o.concerned_office_id"
        " FROM hr.v_internal_audit_register v" + _OBS_UPDATED
    ),
    create=(
        "concerned_office_id",
        "duration_text",
        "title",
        "branch_answer",
        "controlling_authority_comment",
        "division_ho_comment",
    ),
    required=("concerned_office_id", "title"),
    create_call="SELECT hr.add_design_internal_audit(%s, %s, %s, %s, %s, %s)",
    edit=("duration_text", "title"),
    actions={"respond": _RESPOND},
)

R["disc.p1"] = replace(
    R["disc.p1"],
    source=(
        "SELECT v.observation_id AS id, v.*, o.updated_at, o.concerned_office_id, o.received_on,"
        " o.audit_type_text, o.charged_employee_text, o.prl_date, o.reported_to_hrd_on,"
        " o.dealing_officer_text, o.comments AS entry_comments"
        " FROM hr.v_part1_special_objections v" + _OBS_UPDATED
    ),
    create=(
        "concerned_office_id",
        "received_on",
        "audit_type_text",
        "description",
        "charged_employee_text",
        "charged_designation_id",
        "prl_date",
        "reported_to_hrd_on",
        "dealing_officer_text",
        "comments",
    ),
    required=("concerned_office_id", "description"),
    create_fixed=_design_entry("part1", "icc", proposed_part="part_1"),
    create_defaults={"raised_by_office_id": _SAME_OFFICE, "title": _TITLE_OF},
    edit=(
        "received_on",
        "audit_type_text",
        "description",
        "charged_employee_text",
        "charged_designation_id",
        "prl_date",
        "reported_to_hrd_on",
        "dealing_officer_text",
        "comments",
    ),
)

R["disc.ca"] = replace(
    R["disc.ca"],
    source=(
        "SELECT v.observation_id AS id, v.*, o.updated_at, o.concerned_office_id"
        " FROM hr.v_commercial_audit_register v" + _OBS_UPDATED
    ),
    create=(
        "concerned_office_id",
        "duration_text",
        "para_no",
        "description",
        "compliance_date",
        "bilateral_meeting_on",
        "comments",
    ),
    required=("concerned_office_id", "description"),
    create_fixed=_design_entry("commercial", "other"),
    create_defaults={"raised_by_office_id": _SAME_OFFICE, "title": _TITLE_OF},
    edit=("duration_text", "para_no", "description", "compliance_date", "bilateral_meeting_on", "comments"),
)

R["disc.ret"] = replace(
    R["disc.ret"],
    source=(
        "SELECT CASE WHEN v.source = 'register' THEN v.observation_id ELSE md5(v.source"
        " || coalesce(v.observation_id::text, '') || coalesce(v.loan_id::text, '')"
        " || coalesce(v.employee_id::text, ''))::uuid END AS id, v.*,"
        " coalesce(o.updated_at, now()) AS updated_at, o.irregularity_amount_poisha"
        " FROM hr.v_retired_liabilities v LEFT JOIN hr.audit_observations o"
        " ON o.id = v.observation_id AND v.source = 'register'"
    ),
    create=(
        "concerned_office_id",
        "audit_type_text",
        "para_no",
        "title",
        "irregularity_amount_poisha",
        "comments",
    ),
    required=("concerned_office_id", "title"),
    create_fixed=_design_entry("retired", "other"),
    create_defaults={
        "raised_by_office_id": _SAME_OFFICE,
        "description": "SELECT %(title)s::text",
    },
    edit=("audit_type_text", "para_no", "title", "irregularity_amount_poisha", "comments"),
)

# Monthly statement per branch; counts default from hr.bb_audit_report() (spec 23 c).
_BB_OF: LiteralString = (
    " FROM hr.bb_audit_report(%(statement_month)s::date) r WHERE r.office_id = %(office_id)s::uuid"
)
R["disc.bb"] = Register(
    resource="disciplinary_cases",
    table="bb_audit_statements",
    source=(
        "SELECT t.*, o.name_en AS office_name_en FROM hr.bb_audit_statements t"
        " JOIN hr.offices o ON o.id = t.office_id"
    ),
    fields={
        "office": F("office_id", "uuid"),
        "month": F("statement_month", "date", sortable=True),
        "active": F("is_active", "bool"),
    },
    text=("office_name_en", "comments"),
    sort="-month",
    create=(
        "office_id",
        "statement_month",
        "unsettled_fy_start_paras",
        "received_paras",
        "settled_paras",
        "unsettled_month_end_paras",
        "comments",
    ),
    required=("office_id", "statement_month"),
    create_defaults={
        "statement_month": (
            "SELECT date_trunc('month', coalesce(%(statement_month)s::date, current_date))::date"
        ),
        "unsettled_fy_start_paras": "SELECT coalesce((SELECT r.fy_opening_paras" + _BB_OF + "), 0)",
        "received_paras": "SELECT coalesce((SELECT r.received_in_month" + _BB_OF + "), 0)",
        "settled_paras": "SELECT coalesce((SELECT r.settled_in_month" + _BB_OF + "), 0)",
        "unsettled_month_end_paras": (
            "SELECT coalesce((SELECT r.unsettled_at_month_end" + _BB_OF + "),"
            " greatest(%(unsettled_fy_start_paras)s::int + %(received_paras)s::int"
            " - %(settled_paras)s::int, 0))"
        ),
    },
    edit=(
        "unsettled_fy_start_paras",
        "received_paras",
        "settled_paras",
        "unsettled_month_end_paras",
        "comments",
    ),
    actions={
        "deactivate": Action(perm="edit", set={"is_active": False}),
        "activate": Action(perm="edit", set={"is_active": True}),
    },
)

REGISTERS = R
