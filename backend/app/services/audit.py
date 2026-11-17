"""Read-only audit views (spec 32 I)."""

from app.listing import F, ListSpec, table

AUDIT_LOG = ListSpec(
    source=table("hr", "v_audit_log"),
    fields={
        "user": F("user_id", "uuid"),
        "username": F("username", "text", sortable=True),
        "table_name": F("table_name", "text", sortable=True),
        "row_id": F("row_id", "uuid"),
        "action": F("action", "text", sortable=True),
        "occurred_at": F("occurred_at", "date", sortable=True, timestamp=True),
    },
    text_columns=("table_name", "username"),
    default_sort="-occurred_at",
)

LOGIN_ATTEMPTS = ListSpec(
    source=table("hr", "login_attempts"),
    fields={
        "username": F("username_tried", "text", sortable=True),
        "user": F("user_id", "uuid"),
        "success": F("success", "bool"),
        "attempted_at": F("attempted_at", "date", sortable=True, timestamp=True),
    },
    text_columns=("username_tried", "client_ip"),
    default_sort="-attempted_at",
)

SENSITIVE_REVEALS = ListSpec(
    source=table("hr", "sensitive_reveals"),
    fields={
        "user": F("user_id", "uuid"),
        "employee": F("employee_id", "uuid"),
        "field": F("field_name", "text", sortable=True),
        "revealed_at": F("revealed_at", "date", sortable=True, timestamp=True),
    },
    text_columns=("field_name",),
    default_sort="-revealed_at",
)
