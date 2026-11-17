"""The shared list pattern (spec 32 A), used by every list endpoint.

Query parameters:
  page (default 1), page_size (default 25, max 200),
  sort      comma list of field names, '-' prefix for descending,
  q         keyword, ILIKE on the endpoint's text columns; '*' and '?' are wildcards
            (without a wildcard the keyword matches anywhere in the text),
  f.<field>.<op>=<value>  filters; op is one of eq, ne, lt, le, gt, ge, between ('a,b'),
            in (comma list), is_null, not_null, like (wildcards), contains, starts_with,
  match     all (default) or any - how the filters combine.
Every endpoint declares a ListSpec: an allow-list of fields with their types. Any other
field, op or a value that does not fit the type -> 422 'invalid_filter'.

Safety: the source, column names and sort directions come only from the ListSpec in the
code and are composed with psycopg.sql (Identifier / SQL); every value from the request
is a bound parameter. Example: f.joining_date.between=2020-01-01,2021-12-31 becomes
    "joining_date" BETWEEN %s AND %s    with params [date(2020, 1, 1), date(2021, 12, 31)]
Other query parameters are ignored here (endpoints may read their own, e.g. ?district=).
"""

import uuid
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from datetime import date, timedelta
from typing import Any, Literal

from psycopg import AsyncConnection, sql
from psycopg.rows import dict_row
from starlette.datastructures import QueryParams

from app.errors import AppError
from app.updating import with_version

FieldType = Literal["text", "int", "money", "date", "bool", "uuid"]

DEFAULT_PAGE_SIZE = 25
MAX_PAGE_SIZE = 200
MAX_IN_VALUES = 200

_COMPARE = {
    "eq": sql.SQL("{} = %s"),
    "ne": sql.SQL("{} <> %s"),
    "lt": sql.SQL("{} < %s"),
    "le": sql.SQL("{} <= %s"),
    "gt": sql.SQL("{} > %s"),
    "ge": sql.SQL("{} >= %s"),
}
_TEXT_OPS = frozenset({"like", "contains", "starts_with"})
_RANGE_OPS = frozenset({"lt", "le", "gt", "ge", "between"})
_ALL_OPS = frozenset({*_COMPARE, "between", "in", "is_null", "not_null", *_TEXT_OPS})
_OPS_BY_TYPE: dict[str, frozenset[str]] = {
    "text": _ALL_OPS,
    "int": _ALL_OPS - _TEXT_OPS,
    "money": _ALL_OPS - _TEXT_OPS,
    "date": _ALL_OPS - _TEXT_OPS,
    "bool": frozenset({"eq", "ne", "in", "is_null", "not_null"}),
    "uuid": frozenset({"eq", "ne", "in", "is_null", "not_null"}),
}
# A timestamptz column filtered by Dhaka calendar days ('in' is not offered).
_TIMESTAMP_OPS = frozenset({"eq", "ne", "lt", "le", "gt", "ge", "between", "is_null", "not_null"})


@dataclass(frozen=True, slots=True)
class F:
    """One filterable field: its column in the source and its type. timestamp=True marks a
    timestamptz column that is filtered with 'date' values (whole days in Asia/Dhaka)."""

    column: str
    type: FieldType
    sortable: bool = False
    timestamp: bool = False


@dataclass(frozen=True, slots=True)
class ListSpec:
    """source: a constant SQL fragment for FROM (see table()); columns: the select list
    (None = every column of the source); key: the unique column used to make the order
    stable."""

    source: sql.Composable
    fields: Mapping[str, F]
    text_columns: tuple[str, ...]
    default_sort: str
    columns: tuple[str, ...] | None = None
    key: str = "id"
    row_out: Callable[[dict[str, Any]], dict[str, Any]] = field(default=with_version)


def table(schema: str, name: str) -> sql.Composable:
    """FROM source for a table or view."""
    return sql.Identifier(schema, name)


def subquery(text: sql.SQL) -> sql.Composable:
    """FROM source for a constant subquery written in the code (never from a request)."""
    return sql.SQL("({})").format(text)


def _invalid(message: str, **detail: Any) -> AppError:
    return AppError(422, "invalid_filter", message, detail)


def like_pattern(value: str, wildcards: bool = True) -> str:
    """Escapes LIKE's own special characters; then '*' -> '%' and '?' -> '_'."""
    escaped = value.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
    if wildcards:
        escaped = escaped.replace("*", "%").replace("?", "_")
    return escaped


def _convert(name: str, op: str, kind: FieldType, raw: str) -> Any:
    """One value of the field's type, or 422 naming the field and op."""
    try:
        if kind == "text":
            return raw
        if kind in ("int", "money"):
            if not raw.strip().lstrip("-").isdigit():
                raise ValueError(raw)
            return int(raw)
        if kind == "date":
            return date.fromisoformat(raw.strip())
        if kind == "bool":
            lowered = raw.strip().lower()
            if lowered not in ("true", "false"):
                raise ValueError(raw)
            return lowered == "true"
        if kind == "uuid":
            return uuid.UUID(raw.strip())
    except ValueError:
        pass
    raise _invalid(f"Value for '{name}' ({op}) is not a valid {kind}.", field=name, op=op, type=kind)


@dataclass(slots=True)
class _Filter:
    name: str
    spec: F
    op: str
    raw: str


def _parse_filters(spec: ListSpec, params: QueryParams) -> list[_Filter]:
    filters: list[_Filter] = []
    for key, raw in params.multi_items():
        if not key.startswith("f."):
            continue
        name, dot, op = key[2:].rpartition(".")
        if not dot or not name:
            raise _invalid(f"Filter '{key}' must look like f.<field>.<op>.", parameter=key)
        field_spec = spec.fields.get(name)
        if field_spec is None:
            raise _invalid(f"Unknown filter field '{name}'.", field=name, allowed=sorted(spec.fields))
        allowed = _TIMESTAMP_OPS if field_spec.timestamp else _OPS_BY_TYPE[field_spec.type]
        if op not in allowed:
            raise _invalid(
                f"Operator '{op}' is not allowed for '{name}'.", field=name, op=op, allowed=sorted(allowed)
            )
        filters.append(_Filter(name, field_spec, op, raw))
    return filters


def _condition(flt: _Filter) -> tuple[sql.Composable, list[Any]]:
    col = sql.Identifier(flt.spec.column)
    name, op, kind, raw = flt.name, flt.op, flt.spec.type, flt.raw

    if op == "is_null":
        return sql.SQL("{} IS NULL").format(col), []
    if op == "not_null":
        return sql.SQL("{} IS NOT NULL").format(col), []
    if op in _TEXT_OPS:
        pattern = {
            "like": like_pattern(raw),
            "contains": "%" + like_pattern(raw, wildcards=False) + "%",
            "starts_with": like_pattern(raw, wildcards=False) + "%",
        }[op]
        return sql.SQL("{} ILIKE %s").format(col), [pattern]
    if op == "between":
        parts = raw.split(",")
        if len(parts) != 2:
            raise _invalid(f"'{name}' between needs two values 'a,b'.", field=name, op=op)
        low, high = (_convert(name, op, kind, p) for p in parts)
        if flt.spec.timestamp:
            return sql.SQL("({c} >= %s AND {c} < %s)").format(c=col), [low, high + timedelta(days=1)]
        return sql.SQL("{} BETWEEN %s AND %s").format(col), [low, high]
    if op == "in":
        values = [_convert(name, op, kind, p) for p in raw.split(",")]
        if len(values) > MAX_IN_VALUES:
            raise _invalid(f"'{name}' in accepts at most {MAX_IN_VALUES} values.", field=name, op=op)
        return sql.SQL("{} = ANY(%s)").format(col), [values]

    value = _convert(name, op, kind, raw)
    if flt.spec.timestamp:  # whole Dhaka days; the connection runs with TimeZone=Asia/Dhaka
        day, next_day = value, value + timedelta(days=1)
        timestamp_conditions: dict[str, tuple[sql.SQL, list[Any]]] = {
            "eq": (sql.SQL("({c} >= %s AND {c} < %s)"), [day, next_day]),
            "ne": (sql.SQL("NOT ({c} >= %s AND {c} < %s)"), [day, next_day]),
            "lt": (sql.SQL("{c} < %s"), [day]),
            "le": (sql.SQL("{c} < %s"), [next_day]),
            "gt": (sql.SQL("{c} >= %s"), [next_day]),
            "ge": (sql.SQL("{c} >= %s"), [day]),
        }
        template, params = timestamp_conditions[op]
        return template.format(c=col), params
    return _COMPARE[op].format(col), [value]


def _keyword(spec: ListSpec, q: str) -> tuple[sql.Composable, list[Any]] | None:
    q = q.strip()
    if not q or not spec.text_columns:
        return None
    if "*" in q or "?" in q:
        pattern = like_pattern(q)
    else:
        pattern = "%" + like_pattern(q, wildcards=False) + "%"
    parts = [sql.SQL("{} ILIKE %s").format(sql.Identifier(c)) for c in spec.text_columns]
    return sql.SQL("({})").format(sql.SQL(" OR ").join(parts)), [pattern] * len(parts)


def _order(spec: ListSpec, sort: str) -> sql.Composable:
    items: list[sql.Composable] = []
    seen: set[str] = set()
    for token in [t.strip() for t in sort.split(",") if t.strip()]:
        descending = token.startswith("-")
        name = token.lstrip("-")
        field_spec = spec.fields.get(name)
        if field_spec is None or not field_spec.sortable:
            raise _invalid(f"Cannot sort by '{name}'.", field=name, sortable=_sortable(spec))
        if field_spec.column in seen:
            continue
        seen.add(field_spec.column)
        direction = sql.SQL("DESC NULLS LAST") if descending else sql.SQL("ASC NULLS FIRST")
        items.append(sql.SQL("{} {}").format(sql.Identifier(field_spec.column), direction))
    if spec.key not in seen:
        items.append(sql.Identifier(spec.key))
    return sql.SQL(", ").join(items)


def _sortable(spec: ListSpec) -> list[str]:
    return sorted(n for n, f in spec.fields.items() if f.sortable)


def _int_param(params: QueryParams, name: str, default: int, low: int, high: int) -> int:
    raw = params.get(name)
    if raw is None or raw == "":
        return default
    if not raw.isdigit() or not low <= int(raw) <= high:
        raise _invalid(f"'{name}' must be a whole number from {low} to {high}.", parameter=name)
    return int(raw)


async def run_list(
    conn: AsyncConnection[Any],
    spec: ListSpec,
    params: QueryParams,
    base_where: tuple[sql.Composable, Sequence[Any]] | None = None,
) -> dict[str, Any]:
    """Runs one page of the list. base_where is a fixed condition from the endpoint's code
    (with its own parameters), always ANDed."""
    page = _int_param(params, "page", 1, 1, 1_000_000)
    page_size = _int_param(params, "page_size", DEFAULT_PAGE_SIZE, 1, MAX_PAGE_SIZE)
    match = (params.get("match") or "all").lower()
    if match not in ("all", "any"):
        raise _invalid("'match' must be 'all' or 'any'.", parameter="match")

    where: list[sql.Composable] = []
    values: list[Any] = []
    if base_where is not None:
        where.append(sql.SQL("({})").format(base_where[0]))
        values.extend(base_where[1])

    filter_parts: list[sql.Composable] = []
    for flt in _parse_filters(spec, params):
        condition, condition_values = _condition(flt)
        filter_parts.append(condition)
        values.extend(condition_values)
    if filter_parts:
        joiner = sql.SQL(" OR ") if match == "any" else sql.SQL(" AND ")
        where.append(sql.SQL("({})").format(joiner.join(filter_parts)))

    keyword = _keyword(spec, params.get("q") or "")
    if keyword is not None:
        where.append(keyword[0])
        values.extend(keyword[1])

    select_list: sql.Composable = (
        sql.SQL(", ").join(sql.Identifier("t", c) for c in spec.columns)
        if spec.columns
        else sql.SQL("t.*")
    )
    query = sql.SQL(
        "SELECT {select}, count(*) OVER () AS _total FROM {source} AS t{where} ORDER BY {order}"
        " LIMIT %s OFFSET %s"
    ).format(
        select=select_list,
        source=spec.source,
        where=sql.SQL(" WHERE ") + sql.SQL(" AND ").join(where) if where else sql.SQL(""),
        order=_order(spec, params.get("sort") or spec.default_sort),
    )
    values.extend([page_size, (page - 1) * page_size])

    async with conn.cursor(row_factory=dict_row) as cur:
        await cur.execute(query, values)
        rows = await cur.fetchall()

    total = int(rows[0]["_total"]) if rows else 0
    if not rows and page > 1:  # past the end: count without paging
        async with conn.cursor() as cur:
            count_query = sql.SQL("SELECT count(*) FROM {source} AS t{where}").format(
                source=spec.source,
                where=sql.SQL(" WHERE ") + sql.SQL(" AND ").join(where) if where else sql.SQL(""),
            )
            await cur.execute(count_query, values[:-2])
            found = await cur.fetchone()
            total = int(found[0]) if found else 0

    items = []
    for row in rows:
        row.pop("_total", None)
        items.append(spec.row_out(row))
    return {
        "items": items,
        "page": page,
        "page_size": page_size,
        "total": total,
        "has_more": page * page_size < total,
    }
