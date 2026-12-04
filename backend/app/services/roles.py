"""Roles, the permission grid and field rules (spec 32 C).

These tables have no row-level security (specs/04): writes are guarded here. Besides
the router's users_roles permission, a user who is not super_admin
  - may only grant a flag (view, create, edit, approve, export) they hold themselves on
    that resource, and only an 'edit' field rule on a resource they can edit;
  - may not change the grid of a system role.
So no one can widen access beyond their own (functional rule of spec 32).
"""

import uuid
from typing import Any, LiteralString

from psycopg import AsyncConnection, sql

from app.approvals import handler
from app.db import fetch_all, fetch_one, fetch_val
from app.errors import AppError
from app.listing import F, ListSpec, subquery, table
from app.schemas.common import UpdateArgs
from app.schemas.roles import FieldRuleArgs, FieldRuleUpdateArgs, RoleCreate, SetPermissionsArgs
from app.services.common import one_or_404
from app.updating import apply_update, with_version

ROLES = ListSpec(
    source=table("hr", "roles"),
    fields={
        "code": F("role_code", "text", sortable=True),
        "name": F("name_en", "text", sortable=True),
        "active": F("is_active", "bool"),
        "system": F("is_system", "bool"),
    },
    text_columns=("role_code", "name_en", "name_bn"),
    default_sort="code",
)
ROLE_EDITABLE = frozenset({"name_en", "name_bn", "description", "is_active"})
SYSTEM_ROLE_EDITABLE = frozenset({"name_en", "name_bn", "description"})

FIELD_RULES = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT fr.*, res.resource_code FROM hr.field_rules fr"
            " JOIN hr.resources res ON res.id = fr.resource_id"
        )
    ),
    fields={
        "resource": F("resource_code", "text", sortable=True),
        "field": F("field_name", "text", sortable=True),
        "access": F("access", "text"),
        "required": F("is_required", "bool"),
    },
    text_columns=("resource_code", "field_name"),
    default_sort="resource,field",
)
FIELD_RULE_EDITABLE = frozenset({"access", "is_required"})

ACTIONS = ("view", "create", "edit", "approve", "export")

_GET_ROLE: LiteralString = "SELECT * FROM hr.roles WHERE id = %s"
_IS_SUPER: LiteralString = "SELECT hr.holds_role((SELECT id FROM hr.roles WHERE role_code = 'super_admin'))"
_HAS: LiteralString = "SELECT hr.has_permission(%s, %s)"
_INSERT_ROLE: LiteralString = (
    "INSERT INTO hr.roles (role_code, name_en, name_bn, description) VALUES (%s, %s, %s, %s) RETURNING *"
)
_GRID: LiteralString = (
    "SELECT resource_id, resource_code, resource_name_en, module_code,"
    " can_view, can_create, can_edit, can_approve, can_export"
    " FROM hr.v_role_permission_grid WHERE role_id = %s ORDER BY resource_code"
)
_UPSERT_PERMISSION: LiteralString = (
    "INSERT INTO hr.role_permissions"
    " (role_id, resource_id, can_view, can_create, can_edit, can_approve, can_export)"
    " SELECT %s, res.id, %s, %s, %s, %s, %s FROM hr.resources res WHERE res.resource_code = %s"
    " ON CONFLICT (role_id, resource_id) DO UPDATE SET"
    " can_view = EXCLUDED.can_view, can_create = EXCLUDED.can_create, can_edit = EXCLUDED.can_edit,"
    " can_approve = EXCLUDED.can_approve, can_export = EXCLUDED.can_export"
    " RETURNING id"
)
_INSERT_FIELD_RULE: LiteralString = (
    "INSERT INTO hr.field_rules (role_id, resource_id, field_name, access, is_required)"
    " SELECT %s, res.id, %s, %s, %s FROM hr.resources res WHERE res.resource_code = %s"
    " RETURNING *"
)
_FIELD_RULE: LiteralString = (
    "SELECT fr.role_id, res.resource_code FROM hr.field_rules fr"
    " JOIN hr.resources res ON res.id = fr.resource_id WHERE fr.id = %s"
)


async def get_role(conn: AsyncConnection[Any], role_id: Any) -> dict[str, Any]:
    return await one_or_404(conn, _GET_ROLE, (role_id,), "role")


async def is_super_admin(conn: AsyncConnection[Any]) -> bool:
    return bool(await fetch_val(conn, _IS_SUPER))


async def _require_held(conn: AsyncConnection[Any], resource_code: str, action: str) -> None:
    if not await fetch_val(conn, _HAS, (resource_code, action)):
        raise AppError(
            403,
            "grant_wider_than_own",
            f"You cannot grant '{action}' on '{resource_code}': you do not hold it yourself.",
            {"resource": resource_code, "action": action},
        )


@handler("roles.create", RoleCreate)
async def create_role(conn: AsyncConnection[Any], args: RoleCreate) -> dict[str, Any]:
    row = await fetch_one(conn, _INSERT_ROLE, (args.role_code, args.name_en, args.name_bn, args.description))
    assert row is not None  # noqa: S101
    return with_version(row)


@handler("roles.update", UpdateArgs)
async def update_role(conn: AsyncConnection[Any], args: UpdateArgs) -> dict[str, Any]:
    role = await get_role(conn, args.id)
    allowed = SYSTEM_ROLE_EDITABLE if role["is_system"] else ROLE_EDITABLE
    return await apply_update(conn, ("hr", "roles"), args.id, args.version, args.changes, allowed)


async def permission_grid(conn: AsyncConnection[Any], role_id: Any) -> dict[str, Any]:
    role = await get_role(conn, role_id)
    return {"role": role, "items": await fetch_all(conn, _GRID, (role_id,))}


@handler("roles.set_permissions", SetPermissionsArgs)
async def set_permissions(conn: AsyncConnection[Any], args: SetPermissionsArgs) -> dict[str, Any]:
    """Upserts the flags of every resource sent (one transaction); others stay as they are."""
    role = await get_role(conn, args.role_id)
    codes = [item.resource_code for item in args.items]
    if len(codes) != len(set(codes)):
        raise AppError(422, "invalid_input", "A resource appears more than once.")
    if not await is_super_admin(conn):
        if role["is_system"]:
            raise AppError(403, "forbidden", "Only a super_admin may change a system role's permissions.")
        for item in args.items:
            for action in ACTIONS:
                if getattr(item, f"can_{action}"):
                    await _require_held(conn, item.resource_code, action)
    for item in args.items:
        found = await fetch_val(
            conn,
            _UPSERT_PERMISSION,
            (
                args.role_id,
                item.can_view,
                item.can_create,
                item.can_edit,
                item.can_approve,
                item.can_export,
                item.resource_code,
            ),
        )
        if found is None:
            raise AppError(
                422,
                "invalid_input",
                f"Unknown resource '{item.resource_code}'.",
                {"resource": item.resource_code},
            )
    return await permission_grid(conn, args.role_id)


def field_rule_filter(role_id: uuid.UUID) -> tuple[sql.Composable, list[Any]]:
    return sql.SQL("role_id = %s"), [role_id]


@handler("roles.add_field_rule", FieldRuleArgs)
async def add_field_rule(conn: AsyncConnection[Any], args: FieldRuleArgs) -> dict[str, Any]:
    await get_role(conn, args.role_id)
    if args.access == "edit" and not await is_super_admin(conn):
        await _require_held(conn, args.resource_code, "edit")
    row = await fetch_one(
        conn,
        _INSERT_FIELD_RULE,
        (args.role_id, args.field_name, args.access, args.is_required, args.resource_code),
    )
    if row is None:
        raise AppError(422, "invalid_input", f"Unknown resource '{args.resource_code}'.")
    return {**with_version(row), "resource_code": args.resource_code}


@handler("roles.update_field_rule", FieldRuleUpdateArgs)
async def update_field_rule(conn: AsyncConnection[Any], args: FieldRuleUpdateArgs) -> dict[str, Any]:
    rule = await fetch_one(conn, _FIELD_RULE, (args.id,))
    if rule is None or rule["role_id"] != args.role_id:
        raise AppError(404, "not_found", "The field rule was not found for this role.")
    if args.changes.get("access") == "edit" and not await is_super_admin(conn):
        await _require_held(conn, rule["resource_code"], "edit")
    row = await apply_update(
        conn, ("hr", "field_rules"), args.id, args.version, args.changes, FIELD_RULE_EDITABLE
    )
    return {**row, "resource_code": rule["resource_code"]}
