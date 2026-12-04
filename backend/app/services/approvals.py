"""Approval requests (inbox, mine) and approval rules (spec 32 F). The decision logic
itself is in app/approvals.py."""

from typing import Any, LiteralString

from psycopg import AsyncConnection, sql

from app.approvals import handler
from app.db import fetch_one
from app.errors import AppError
from app.listing import F, ListSpec, subquery
from app.schemas.approvals import RuleCreate
from app.schemas.common import UpdateArgs
from app.updating import apply_update, with_version

REQUESTS = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT ar.id, ar.resource_id, res.resource_code, ar.action, ar.record_id, ar.payload,"
            " ar.amount_poisha, ar.currency_code, ar.office_id, ar.maker_user_id,"
            " mu.username AS maker_username, ar.status, ar.checker_user_id, ar.decided_at,"
            " ar.decision_note, ar.created_at, ar.updated_at"
            " FROM hr.approval_requests ar"
            " JOIN hr.resources res ON res.id = ar.resource_id"
            " LEFT JOIN hr.app_users mu ON mu.id = ar.maker_user_id"
        )
    ),
    fields={
        "resource": F("resource_code", "text", sortable=True),
        "action": F("action", "text", sortable=True),
        "status": F("status", "text", sortable=True),
        "maker": F("maker_user_id", "uuid"),
        "office": F("office_id", "uuid"),
        "created": F("created_at", "date", sortable=True, timestamp=True),
    },
    text_columns=("resource_code", "maker_username"),
    default_sort="-created",
)

# Pending requests of others that the current user may decide: approve permission on the
# resource (RLS also checks the office scope) and an approver role of a rule, or super_admin.
INBOX_WHERE: tuple[sql.Composable, list[Any]] = (
    sql.SQL(
        "status = 'pending' AND maker_user_id <> hr.current_user_id()"
        " AND hr.has_permission(resource_code, 'approve')"
        " AND (hr.holds_role((SELECT r.id FROM hr.roles r WHERE r.role_code = 'super_admin'))"
        " OR EXISTS (SELECT 1 FROM hr.approval_rules ar WHERE ar.resource_id = t.resource_id"
        " AND ar.action = t.action AND hr.holds_role(ar.approver_role_id)))"
    ),
    [],
)
MINE_WHERE: tuple[sql.Composable, list[Any]] = (sql.SQL("maker_user_id = hr.current_user_id()"), [])

RULES = ListSpec(
    source=subquery(
        sql.SQL(
            "SELECT ar.*, res.resource_code, r.role_code AS approver_role_code"
            " FROM hr.approval_rules ar"
            " JOIN hr.resources res ON res.id = ar.resource_id"
            " JOIN hr.roles r ON r.id = ar.approver_role_id"
        )
    ),
    fields={
        "resource": F("resource_code", "text", sortable=True),
        "action": F("action", "text", sortable=True),
        "role": F("approver_role_code", "text", sortable=True),
        "requires_approval": F("requires_approval", "bool"),
    },
    text_columns=("resource_code", "approver_role_code"),
    default_sort="resource,action",
)
RULE_EDITABLE = frozenset({"requires_approval", "max_amount_poisha"})

_INSERT_RULE: LiteralString = (
    "INSERT INTO hr.approval_rules"
    " (resource_id, action, requires_approval, max_amount_poisha, approver_role_id)"
    " SELECT res.id, %s, %s, %s, r.id FROM hr.resources res, hr.roles r"
    " WHERE res.resource_code = %s AND r.role_code = %s RETURNING *"
)


@handler("rules.create", RuleCreate)
async def create_rule(conn: AsyncConnection[Any], args: RuleCreate) -> dict[str, Any]:
    row = await fetch_one(
        conn,
        _INSERT_RULE,
        (
            args.action,
            args.requires_approval,
            args.max_amount_poisha,
            args.resource_code,
            args.approver_role_code,
        ),
    )
    if row is None:
        raise AppError(422, "invalid_input", "Unknown resource or approver role.")
    return {
        **with_version(row),
        "resource_code": args.resource_code,
        "approver_role_code": args.approver_role_code,
    }


@handler("rules.update", UpdateArgs)
async def update_rule(conn: AsyncConnection[Any], args: UpdateArgs) -> dict[str, Any]:
    return await apply_update(
        conn, ("hr", "approval_rules"), args.id, args.version, args.changes, RULE_EDITABLE
    )
