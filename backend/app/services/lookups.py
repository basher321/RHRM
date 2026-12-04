"""Drop-down lookups (spec 33 H): [{id, code, name_en, name_bn, extra}] of active rows.

Each lookup is one constant query. Rows come in sort_order where the table has one;
offices, departments and geography have none and come in code / name order. Offices
are limited to the user's scope unless ?all=true and the user has all-offices scope.
"""

from typing import Any, LiteralString

from psycopg import AsyncConnection

from app.db import fetch_all
from app.errors import AppError

_QUERIES: dict[str, LiteralString] = {
    "designations": (
        "SELECT id, desig_code AS code, name_en, name_bn, jsonb_build_object("
        "'short_name', short_name, 'grade_no', default_grade_no, 'staff_category', staff_category,"
        " 'cadre', cadre, 'rank_order', rank_order, 'grade_confirmed', grade_confirmed) AS extra"
        " FROM hr.designations WHERE is_active ORDER BY sort_order, rank_order"
    ),
    "posts": (
        "SELECT id, post_code AS code, name_en, name_bn, jsonb_build_object("
        "'allowed_office_levels', allowed_office_levels, 'is_head_of_office', is_head_of_office) AS extra"
        " FROM hr.posts WHERE is_active ORDER BY sort_order, post_code"
    ),
    "employee_classes": (
        "SELECT id, class_code AS code, name_en, name_bn,"
        " jsonb_build_object('is_regular', is_regular) AS extra"
        " FROM hr.employee_classes WHERE is_active ORDER BY sort_order, class_code"
    ),
    "employment_statuses": (
        "SELECT id, status_code AS code, name_en, name_bn, jsonb_build_object("
        "'status_kind', status_kind, 'draws_salary', draws_salary) AS extra"
        " FROM hr.employment_statuses WHERE is_active ORDER BY sort_order, status_code"
    ),
    "quota_types": (
        "SELECT id, quota_code AS code, name_en, name_bn, '{}'::jsonb AS extra"
        " FROM hr.quota_types WHERE is_active ORDER BY sort_order, quota_code"
    ),
    "religions": (
        "SELECT id, religion_code AS code, name_en, name_bn, '{}'::jsonb AS extra"
        " FROM hr.religions WHERE is_active ORDER BY sort_order, religion_code"
    ),
    "exam_levels": (
        "SELECT id, level_code AS code, name_en, name_bn, jsonb_build_object("
        "'level_rank', level_rank, 'needs_board', needs_board) AS extra"
        " FROM hr.exam_levels WHERE is_active ORDER BY sort_order, level_rank"
    ),
    "education_boards": (
        "SELECT id, board_code AS code, name_en, name_bn, '{}'::jsonb AS extra"
        " FROM hr.education_boards WHERE is_active ORDER BY sort_order, board_code"
    ),
    "geo_divisions": (
        "SELECT id, code, name_en, name_bn, '{}'::jsonb AS extra FROM hr.geo_divisions ORDER BY name_en"
    ),
    "geo_districts": (
        "SELECT id, code, name_en, name_bn, jsonb_build_object('division_id', geo_division_id) AS extra"
        " FROM hr.geo_districts WHERE (%(division)s::uuid IS NULL OR geo_division_id = %(division)s::uuid)"
        " ORDER BY name_en"
    ),
    "geo_thanas": (
        "SELECT id, code, name_en, name_bn, jsonb_build_object('district_id', geo_district_id) AS extra"
        " FROM hr.geo_thanas WHERE (%(district)s::uuid IS NULL OR geo_district_id = %(district)s::uuid)"
        " ORDER BY name_en"
    ),
    "offices": (
        "SELECT o.id, o.office_code AS code, o.name_en, o.name_bn, jsonb_build_object("
        "'office_level', o.office_level, 'parent_id', o.parent_id) AS extra"
        " FROM hr.offices o"
        " WHERE o.is_active"
        " AND (%(level)s::text IS NULL OR o.office_level = %(level)s::text)"
        " AND (%(parent)s::uuid IS NULL OR o.parent_id = %(parent)s::uuid)"
        " AND ((%(all)s AND hr.has_all_offices())"
        "      OR o.id IN (SELECT s FROM hr.user_scope_offices() AS s))"
        " ORDER BY o.office_code"
    ),
    "leave_types": (
        "SELECT id, leave_code AS code, name_en, name_bn, jsonb_build_object('has_balance', has_balance) AS"
        " extra"
        " FROM hr.leave_types WHERE is_active ORDER BY sort_order, leave_code"
    ),
    "medical_claim_types": (
        "SELECT id, claim_type_code AS code, name_en, name_bn, '{}'::jsonb AS extra"
        " FROM hr.medical_claim_types WHERE is_active ORDER BY sort_order, claim_type_code"
    ),
    "nominee_schemes": (
        "SELECT id, scheme_code AS code, name_en, name_bn, '{}'::jsonb AS extra"
        " FROM hr.nominee_schemes WHERE is_active ORDER BY sort_order, scheme_code"
    ),
    "training_courses": (
        "SELECT id, course_code AS code, title_en AS name_en, title_bn AS name_bn, jsonb_build_object("
        "'trainee_level', trainee_level) AS extra FROM hr.training_courses WHERE is_active"
        " ORDER BY sort_order, course_code"
    ),
    "pay_grades": (
        "SELECT g.id, s.scale_code || '-' || g.grade_no AS code,"
        " 'Grade ' || g.grade_no || ' (' || s.name_en || ')' AS name_en, NULL::text AS name_bn,"
        " jsonb_build_object('grade_no', g.grade_no, 'start_basic_poisha', g.start_basic_poisha) AS extra"
        " FROM hr.pay_grades g JOIN hr.pay_scales s ON s.id = g.pay_scale_id"
        " ORDER BY s.effective_from DESC, g.grade_no"
    ),
    "loan_types": (
        "SELECT id, loan_type_code AS code, name_en, name_bn, jsonb_build_object("
        "'default_interest_bps', default_interest_bps, 'max_installments', max_installments) AS extra"
        " FROM hr.loan_types WHERE is_active ORDER BY sort_order, loan_type_code"
    ),
    "welfare_schemes": (
        "SELECT id, scheme_code AS code, name_en, name_bn, jsonb_build_object("
        "'scheme_kind', scheme_kind, 'amount_poisha', amount_poisha) AS extra"
        " FROM hr.welfare_schemes WHERE is_active ORDER BY sort_order, scheme_code"
    ),
    "acr_templates": (
        "SELECT id, template_code AS code, name_en, name_bn, '{}'::jsonb AS extra"
        " FROM hr.acr_form_templates WHERE is_active ORDER BY name_en"
    ),
    "pf_accounts": (
        "SELECT a.id, a.index_no AS code, a.index_no || ' - ' || coalesce(n.name_en, '') AS name_en,"
        " NULL::text AS name_bn, jsonb_build_object('employee_id', a.employee_id) AS extra"
        " FROM hr.pf_accounts a JOIN hr.employees e ON e.id = a.employee_id"
        " LEFT JOIN hr.employee_names n ON n.employee_id = a.employee_id AND n.effective_to IS NULL"
        " WHERE a.status = 'active' ORDER BY a.index_no"
    ),
    "training_calendars": (
        "SELECT id, fiscal_year::text AS code, 'FY ' || hr.fiscal_year_label(fiscal_year) AS name_en,"
        " NULL::text AS name_bn, '{}'::jsonb AS extra FROM hr.training_calendars ORDER BY fiscal_year DESC"
    ),
    "audits": (
        "SELECT a.id, a.audit_no AS code, a.audit_no || ' - ' || o.name_en AS name_en, NULL::text AS name_bn,"
        " jsonb_build_object('audit_kind', a.audit_kind) AS extra"
        " FROM hr.audits a JOIN hr.offices o ON o.id = a.audited_office_id ORDER BY a.report_received_on DESC"
    ),
    "loan_applications": (
        "SELECT a.id, a.application_no AS code, a.application_no || ' - ' || coalesce(n.name_en, '') AS"
        " name_en,"
        " NULL::text AS name_bn, jsonb_build_object('employee_id', a.employee_id, 'loan_type_id',"
        " a.loan_type_id,"
        " 'requested_amount_poisha', a.requested_amount_poisha) AS extra"
        " FROM hr.loan_applications a JOIN hr.employees e ON e.id = a.employee_id"
        " LEFT JOIN hr.employee_names n ON n.employee_id = a.employee_id AND n.effective_to IS NULL"
        " WHERE a.status = 'submitted' ORDER BY a.applied_on DESC"
    ),
    "loans": (
        "SELECT l.id, l.loan_no AS code, l.loan_no || ' - ' || coalesce(n.name_en, '') AS name_en,"
        " NULL::text AS name_bn, '{}'::jsonb AS extra"
        " FROM hr.loans l JOIN hr.employees e ON e.id = l.employee_id"
        " LEFT JOIN hr.employee_names n ON n.employee_id = l.employee_id AND n.effective_to IS NULL"
        " WHERE l.status IN ('sanctioned', 'disbursed') ORDER BY l.loan_no"
    ),
    "acrs": (
        "SELECT a.id, a.acr_year::text AS code, a.acr_year || ' - ' || coalesce(n.name_en, '') AS name_en,"
        " NULL::text AS name_bn, '{}'::jsonb AS extra"
        " FROM hr.acrs a JOIN hr.employees e ON e.id = a.employee_id"
        " LEFT JOIN hr.employee_names n ON n.employee_id = a.employee_id AND n.effective_to IS NULL"
        " WHERE a.status NOT IN ('final', 'cancelled') ORDER BY a.acr_year DESC"
    ),
    "training_institutes": (
        "SELECT id, institute_code AS code, name_en, name_bn, jsonb_build_object('institute_kind',"
        " institute_kind) AS extra"
        " FROM hr.training_institutes WHERE is_active ORDER BY sort_order, institute_code"
    ),
    "training_nominations": (
        "SELECT n.id, b.batch_code AS code, b.batch_code || ' - ' || coalesce(nm.name_en, '') AS name_en,"
        " NULL::text AS name_bn, jsonb_build_object('status', n.status) AS extra"
        " FROM hr.training_nominations n JOIN hr.training_batches b ON b.id = n.batch_id"
        " JOIN hr.employees e ON e.id = n.employee_id"
        " LEFT JOIN hr.employee_names nm ON nm.employee_id = n.employee_id AND nm.effective_to IS NULL"
        " WHERE n.status IN ('attended', 'completed') ORDER BY b.start_date DESC"
    ),
    "departments": (
        "SELECT id, dept_code AS code, name_en, name_bn, jsonb_build_object('office_id', office_id) AS extra"
        " FROM hr.departments WHERE is_active AND (%(office)s::uuid IS NULL OR office_id = %(office)s::uuid)"
        " ORDER BY name_en"
    ),
}
NAMES = tuple(_QUERIES)


async def lookup(conn: AsyncConnection[Any], name: str, params: dict[str, Any]) -> list[dict[str, Any]]:
    query = _QUERIES.get(name)
    if query is None:
        raise AppError(404, "not_found", f"Unknown lookup '{name}'.", {"allowed": list(NAMES)})
    return await fetch_all(conn, query, params)
