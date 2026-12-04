"""Menu builder, personal shortcuts and field help (spec 32 D).

Shortcuts: PUT /me/shortcuts adds or updates the items sent. rakub_app has no DELETE
(CLAUDE.md), so a shortcut cannot be removed through this step's API; items not sent
are kept. Row-level security allows only menu items the user can see (hr.user_menu).
"""

import uuid
from typing import Any, LiteralString

from psycopg import AsyncConnection

from app.approvals import handler
from app.db import fetch_all, fetch_one, fetch_val
from app.errors import AppError
from app.schemas.common import UpdateArgs
from app.schemas.menus import FieldHelpList, MenuCreate, ShortcutList
from app.services.common import nest
from app.updating import apply_update, with_version

MENU_EDITABLE = frozenset(
    {"parent_id", "label_en", "label_bn", "route", "resource_id", "sort_order", "is_active"}
)

_MENUS: LiteralString = (
    "SELECT m.*, res.resource_code, p.menu_code AS parent_code"
    " FROM hr.menu_items m"
    " LEFT JOIN hr.resources res ON res.id = m.resource_id"
    " LEFT JOIN hr.menu_items p ON p.id = m.parent_id"
    " ORDER BY m.sort_order, m.menu_code"
)
_INSERT_MENU: LiteralString = (
    "INSERT INTO hr.menu_items (menu_code, parent_id, label_en, label_bn, route, resource_id, sort_order)"
    " VALUES (%s, %s, %s, %s, %s, %s, %s) RETURNING *"
)
# True when p_new_parent is the item itself or one of its descendants.
_WOULD_CYCLE: LiteralString = (
    "WITH RECURSIVE down (id) AS ("
    " SELECT %s::uuid UNION SELECT m.id FROM hr.menu_items m JOIN down d ON m.parent_id = d.id)"
    " SELECT EXISTS (SELECT 1 FROM down WHERE id = %s::uuid)"
)
_SHORTCUTS: LiteralString = (
    "SELECT s.id, m.menu_code, m.label_en, m.label_bn, m.route, s.label_override, s.sort_order,"
    " s.created_at, s.updated_at"
    " FROM hr.user_shortcuts s JOIN hr.menu_items m ON m.id = s.menu_item_id"
    " WHERE s.user_id = hr.current_user_id()"
    " AND m.menu_code IN (SELECT um.menu_code FROM hr.user_menu() um)"
    " ORDER BY s.sort_order, m.menu_code"
)
_MENU_ID: LiteralString = "SELECT id FROM hr.menu_items WHERE menu_code = %s AND is_active"
_UPSERT_SHORTCUT: LiteralString = (
    "INSERT INTO hr.user_shortcuts (user_id, menu_item_id, label_override, sort_order)"
    " VALUES (hr.current_user_id(), %s, %s, %s)"
    " ON CONFLICT (user_id, menu_item_id) DO UPDATE SET"
    " label_override = EXCLUDED.label_override, sort_order = EXCLUDED.sort_order"
)
_FIELD_HELP: LiteralString = (
    "SELECT id, screen_code, field_name, help_en, help_bn, created_at, updated_at"
    " FROM hr.field_help WHERE screen_code = %s ORDER BY field_name"
)
_UPSERT_HELP: LiteralString = (
    "INSERT INTO hr.field_help (screen_code, field_name, help_en, help_bn) VALUES (%s, %s, %s, %s)"
    " ON CONFLICT (screen_code, field_name) DO UPDATE SET"
    " help_en = EXCLUDED.help_en, help_bn = EXCLUDED.help_bn"
)


async def menu_tree(conn: AsyncConnection[Any]) -> list[dict[str, Any]]:
    return nest(await fetch_all(conn, _MENUS))


@handler("menus.create", MenuCreate)
async def create_menu(conn: AsyncConnection[Any], args: MenuCreate) -> dict[str, Any]:
    row = await fetch_one(
        conn,
        _INSERT_MENU,
        (
            args.menu_code,
            args.parent_id,
            args.label_en,
            args.label_bn,
            args.route,
            args.resource_id,
            args.sort_order,
        ),
    )
    assert row is not None  # noqa: S101
    return with_version(row)


@handler("menus.update", UpdateArgs)
async def update_menu(conn: AsyncConnection[Any], args: UpdateArgs) -> dict[str, Any]:
    parent = args.changes.get("parent_id")
    if parent is not None and await fetch_val(conn, _WOULD_CYCLE, (args.id, uuid.UUID(str(parent)))):
        raise AppError(
            422, "rule_violation", "A menu item cannot be placed under itself or its own children."
        )
    return await apply_update(conn, ("hr", "menu_items"), args.id, args.version, args.changes, MENU_EDITABLE)


async def my_shortcuts(conn: AsyncConnection[Any]) -> list[dict[str, Any]]:
    return [with_version(r) for r in await fetch_all(conn, _SHORTCUTS)]


async def save_shortcuts(conn: AsyncConnection[Any], body: ShortcutList) -> list[dict[str, Any]]:
    """Adds or updates each item; an item the user cannot see is refused by RLS (403)."""
    codes = [i.menu_code for i in body.items]
    if len(codes) != len(set(codes)):
        raise AppError(422, "invalid_input", "A menu item appears more than once.")
    for item in body.items:
        menu_id = await fetch_val(conn, _MENU_ID, (item.menu_code,))
        if menu_id is None:
            raise AppError(
                422,
                "invalid_input",
                f"Unknown menu item '{item.menu_code}'.",
                {"menu_code": item.menu_code},
            )
        await conn.execute(_UPSERT_SHORTCUT, (menu_id, item.label_override, item.sort_order))
    return await my_shortcuts(conn)


async def field_help(conn: AsyncConnection[Any], screen_code: str) -> list[dict[str, Any]]:
    return [with_version(r) for r in await fetch_all(conn, _FIELD_HELP, (screen_code,))]


@handler("field_help.upsert", FieldHelpList)
async def save_field_help(conn: AsyncConnection[Any], args: FieldHelpList) -> dict[str, Any]:
    for item in args.items:
        await conn.execute(_UPSERT_HELP, (item.screen_code, item.field_name, item.help_en, item.help_bn))
    screens = sorted({i.screen_code for i in args.items})
    return {"saved": len(args.items), "screens": {s: await field_help(conn, s) for s in screens}}
