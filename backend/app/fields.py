"""Field rules for API records (spec 33 B).

hr.field_access_map gives the current user's access ('hidden' | 'read' | 'edit') and
required flag for every field that has a rule; a field without a rule follows the
resource permission ('edit' when the user may edit the resource, else 'read').

- apply(): removes every 'hidden' field (and the display fields that come with it) from
  the record before it is serialised, and adds "field_meta" {field: {access, required}}.
  Hidden values therefore never leave the server.
- check_editable(): 403 'field_not_editable' naming the first field sent that is not
  'edit' for the user.
- check_required(): 422 'required_field' listing every required field that is missing.

Some response fields are governed by the rule of the column they come from: nid_last4
by nid_enc, etin_last4 by etin_enc.
"""

from collections.abc import Iterable, Mapping
from dataclasses import dataclass
from typing import Any, LiteralString

from psycopg import AsyncConnection

from app.db import fetch_one
from app.errors import AppError

RULE_SOURCE = {"nid_last4": "nid_enc", "etin_last4": "etin_enc"}

_LOAD: LiteralString = (
    "SELECT hr.has_permission(%s, 'edit') AS can_edit,"
    " coalesce((SELECT jsonb_agg(jsonb_build_object("
    "'field', m.field_name, 'access', m.access, 'required', m.is_required))"
    " FROM hr.field_access_map(%s) m), '[]'::jsonb) AS rules"
)


@dataclass(frozen=True, slots=True)
class FieldRules:
    access_by_rule: dict[str, str]
    required_by_rule: frozenset[str]
    can_edit: bool

    def access(self, field: str) -> str:
        rule = RULE_SOURCE.get(field, field)
        found = self.access_by_rule.get(rule)
        if found is not None:
            return found
        return "edit" if self.can_edit else "read"

    def required(self, field: str) -> bool:
        return RULE_SOURCE.get(field, field) in self.required_by_rule and self.access(field) == "edit"

    def hidden(self, field: str) -> bool:
        return self.access(field) == "hidden"

    def meta(self, fields: Iterable[str]) -> dict[str, dict[str, Any]]:
        return {f: {"access": self.access(f), "required": self.required(f)} for f in fields}

    def apply(
        self,
        record: dict[str, Any],
        fields: Iterable[str],
        companions: Mapping[str, Iterable[str]] | None = None,
    ) -> dict[str, Any]:
        """The record without hidden fields, plus field_meta for `fields`."""
        field_list = list(fields)
        out = dict(record)
        for field in field_list:
            if self.hidden(field):
                out.pop(field, None)
                for extra in (companions or {}).get(field, ()):
                    out.pop(extra, None)
        out["field_meta"] = self.meta(field_list)
        return out

    def check_editable(self, fields: Iterable[str]) -> None:
        for field in fields:
            if self.access(field) != "edit":
                raise AppError(
                    403,
                    "field_not_editable",
                    f"You may not change '{field}'.",
                    {"field": field, "access": self.access(field)},
                )

    def check_required(self, values: Mapping[str, Any], fields: Iterable[str]) -> None:
        missing = [
            f for f in fields if self.required(f) and (values.get(f) is None or values.get(f) in ("", []))
        ]
        if missing:
            raise AppError(
                422,
                "required_field",
                "Required field(s) missing: " + ", ".join(missing) + ".",
                {"fields": missing},
            )


async def load_rules(conn: AsyncConnection[Any], resource_code: str) -> FieldRules:
    """The current user's field rules for a resource (one query)."""
    row = await fetch_one(conn, _LOAD, (resource_code, resource_code))
    rules = (row or {}).get("rules") or []
    return FieldRules(
        access_by_rule={r["field"]: r["access"] for r in rules},
        required_by_rule=frozenset(r["field"] for r in rules if r["required"]),
        can_edit=bool((row or {}).get("can_edit")),
    )
