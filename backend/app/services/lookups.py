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
