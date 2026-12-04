"""Generic register engine (spec 35): list, one, create, update and status actions for
the design's register screens, driven by the definitions in register_defs.py.

Table, column and function names come only from those definitions (constants in the
code); every value from a request is a bound parameter. Business rules stay in the
database triggers; row-level security limits every read and write to the user's scope.
"""

from collections.abc import Mapping
from dataclasses import dataclass, field
from typing import Any, LiteralString

from psycopg import AsyncConnection, sql
from starlette.datastructures import QueryParams

from app.crud import insert, one
from app.db import fetch_val
from app.errors import AppError
from app.listing import F, ListSpec, run_list, subquery
from app.updating import apply_update

Scalar = str | int | float | bool | None


@dataclass(frozen=True)
class Action:
    """A status action. Either `set` (fixed column values, applied with the version
    check) or `call` (a database function taking the record id first, then the `ask`
    fields in order). `ask` maps body keys to columns (for set) or argument order (for
    call); `required` lists body keys that must be present."""

    perm: str
    set: Mapping[str, Any] = field(default_factory=dict)
    ask: tuple[str, ...] = ()
    columns: Mapping[str, str] = field(default_factory=dict)
    required: tuple[str, ...] = ()
    call: LiteralString | None = None


@dataclass(frozen=True)
class Register:
    """resource: hr.resources code. table: the table changed by create / edit / set
    actions. source: a constant SELECT giving one row per record with at least `id` and
    `updated_at`. create / edit: allowed body keys. create_call: optional database
    function used instead of INSERT (arguments = create keys in order; returns the id)."""

    resource: str
    table: str
    source: LiteralString
    fields: Mapping[str, F]
    text: tuple[str, ...]
    sort: str
    create: tuple[str, ...] = ()
    edit: tuple[str, ...] = ()
    actions: Mapping[str, Action] = field(default_factory=dict)
    create_call: LiteralString | None = None
    create_fixed: Mapping[str, Any] = field(default_factory=dict)
    required: tuple[str, ...] = ()
    edit_perm: str = "edit"
    # Design conformance: values the design form does not ask for, filled when not sent.
    # key -> a SELECT returning one value; it may use %(name)s of any create key (None when
    # not sent) and of keys filled before it (dict order).
    create_defaults: Mapping[str, LiteralString] = field(default_factory=dict)
    # Message when a defaulted required value could not be worked out.
    default_messages: Mapping[str, str] = field(default_factory=dict)
    # Create keys used only to work out other values (create_defaults), never inserted.
    create_virtual: tuple[str, ...] = ()
    # The create call stores an encrypted value: the request sets app.enc_key first.
    need_enc_key: bool = False


def spec_of(reg: Register) -> ListSpec:
    return ListSpec(
        source=subquery(sql.SQL(reg.source)),
        fields=reg.fields,
        text_columns=reg.text,
        default_sort=reg.sort,
    )


async def require(conn: AsyncConnection[Any], resource: str, action: str) -> None:
    if not await fetch_val(conn, "SELECT hr.has_permission(%s, %s)", (resource, action)):
        raise AppError(
            403,
            "forbidden",
            f"You do not have '{action}' permission on '{resource}'.",
            {"resource": resource, "action": action},
        )


def _scalars(body: Mapping[str, Any], allowed: tuple[str, ...], required: tuple[str, ...]) -> dict[str, Any]:
    extra = sorted(k for k in body if k not in allowed and k != "version")
    if extra:
        raise AppError(
            422,
            "invalid_input",
            f"These fields cannot be set here: {', '.join(extra)}.",
            {"fields": extra, "allowed": list(allowed)},
        )
    out: dict[str, Any] = {}
    for k in allowed:
        if k not in body:
            continue
        v = body[k]
        if isinstance(v, str):
            v = v.strip()
            if v == "":
                v = None
        if isinstance(v, list):
            # Array columns (e.g. staff_categories, pay_months): a list of plain values.
            if not all(isinstance(x, (str, int)) and not isinstance(x, bool) for x in v):
                raise AppError(422, "invalid_input", f"'{k}' must be a list of plain values.", {"field": k})
            v = [x.strip() if isinstance(x, str) else x for x in v] or None
        elif v is not None and not isinstance(v, (str, int, float, bool)):
            raise AppError(422, "invalid_input", f"'{k}' must be a single value.", {"field": k})
        out[k] = v
    missing = [k for k in required if out.get(k) is None]
    if missing:
        raise AppError(422, "invalid_input", f"Required: {', '.join(missing)}.", {"fields": missing})
    return out


async def list_rows(conn: AsyncConnection[Any], reg: Register, params: QueryParams) -> dict[str, Any]:
    await require(conn, reg.resource, "view")
    return await run_list(conn, spec_of(reg), params)


async def get_row(conn: AsyncConnection[Any], reg: Register, record_id: Any) -> dict[str, Any]:
    return await one(conn, reg.source, "id", record_id, "record")


async def create_row(conn: AsyncConnection[Any], reg: Register, body: Mapping[str, Any]) -> dict[str, Any]:
    await require(conn, reg.resource, "create")
    if not reg.create:
        raise AppError(405, "not_allowed", "New records are not created on this screen.")
    values = _scalars(body, reg.create, ())
    if reg.create_defaults:
        params = {k: values.get(k) for k in (*reg.create, *reg.create_defaults)}
        for key, expr in reg.create_defaults.items():
            if values.get(key) is None:
                values[key] = params[key] = await fetch_val(conn, expr, params)
    missing = [k for k in reg.required if values.get(k) is None]
    for k in missing:
        if k in reg.default_messages:
            raise AppError(422, "invalid_input", reg.default_messages[k], {"fields": missing})
    if missing:
        raise AppError(422, "invalid_input", f"Required: {', '.join(missing)}.", {"fields": missing})
    if reg.create_call is not None:
        args = [values.get(k) for k in reg.create if k not in reg.create_virtual]
        new_id = await fetch_val(conn, reg.create_call, args)
    else:
        stored = {k: v for k, v in values.items() if k not in reg.create_virtual}
        columns = tuple(k for k in (*reg.create, *reg.create_defaults) if k not in reg.create_virtual)
        row = await insert(
            conn,
            ("hr", reg.table),
            {**stored, **reg.create_fixed},
            (*dict.fromkeys(columns), *reg.create_fixed),
        )
        new_id = row["id"]
    return await get_row(conn, reg, new_id)


async def update_row(
    conn: AsyncConnection[Any], reg: Register, record_id: Any, body: Mapping[str, Any]
) -> dict[str, Any]:
    await require(conn, reg.resource, reg.edit_perm)
    if not reg.edit:
        raise AppError(405, "not_allowed", "Records are not edited on this screen.")
    version = body.get("version")
    if not isinstance(version, str):
        raise AppError(422, "invalid_input", "version is required.", {"field": "version"})
    changes = _scalars(body, reg.edit, ())
    await apply_update(conn, ("hr", reg.table), record_id, version, changes, set(reg.edit))
    return await get_row(conn, reg, record_id)


async def run_action(
    conn: AsyncConnection[Any], reg: Register, record_id: Any, name: str, body: Mapping[str, Any]
) -> dict[str, Any]:
    act = reg.actions.get(name)
    if act is None:
        raise AppError(404, "not_found", f"Unknown action '{name}'.", {"allowed": sorted(reg.actions)})
    await require(conn, reg.resource, act.perm)
    asked = _scalars(body, act.ask, act.required)
    if act.call is not None:
        await conn.execute(act.call, [record_id, *(asked.get(k) for k in act.ask)])
        return await get_row(conn, reg, record_id)
    version = body.get("version")
    if not isinstance(version, str):
        raise AppError(422, "invalid_input", "version is required.", {"field": "version"})
    changes = {**act.set, **{act.columns.get(k, k): v for k, v in asked.items() if v is not None}}
    await apply_update(conn, ("hr", reg.table), record_id, version, changes, set(changes))
    return await get_row(conn, reg, record_id)
