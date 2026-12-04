"""Employee documents (spec 33 E): metadata in hr.documents, bytes in the file store.

Every read is under the caller's row-level security: a document of an employee the
caller cannot see does not exist for them (404). storage_key is never returned.
"""

from pathlib import Path
from typing import Any, LiteralString

from fastapi import UploadFile
from psycopg import AsyncConnection, sql
from starlette.concurrency import run_in_threadpool

from app import files
from app.db import fetch_one
from app.errors import AppError
from app.listing import F, ListSpec, table
from app.services.employees import ensure_visible
from app.updating import apply_update, with_version

PUBLIC_COLUMNS = (
    "id",
    "employee_id",
    "doc_kind",
    "title",
    "file_name",
    "mime_type",
    "size_bytes",
    "sha256",
    "uploaded_by",
    "is_active",
    "created_at",
    "updated_at",
)
DOCUMENTS = ListSpec(
    source=table("hr", "documents"),
    columns=PUBLIC_COLUMNS,
    fields={
        "kind": F("doc_kind", "text", sortable=True),
        "title": F("title", "text", sortable=True),
        "mime": F("mime_type", "text"),
        "active": F("is_active", "bool"),
        "uploaded": F("created_at", "date", sortable=True, timestamp=True),
    },
    text_columns=("title", "file_name"),
    default_sort="-uploaded",
)
DOCUMENT_EDITABLE = frozenset({"title", "is_active"})
IMAGE_ONLY_KINDS = frozenset({"photo", "signature"})

_EXISTING: LiteralString = (
    "SELECT * FROM hr.documents WHERE employee_id = %s AND sha256 = %s AND doc_kind = %s AND is_active"
)
_INSERT: LiteralString = (
    "INSERT INTO hr.documents (employee_id, doc_kind, title, file_name, mime_type, size_bytes, sha256,"
    " storage_key, uploaded_by) VALUES (%s, %s, %s, %s, %s, %s, %s, %s, hr.current_user_id()) RETURNING *"
)
_GET: LiteralString = "SELECT * FROM hr.documents WHERE id = %s"


def public(row: dict[str, Any]) -> dict[str, Any]:
    return with_version({k: row[k] for k in PUBLIC_COLUMNS if k in row})


def employee_filter(employee_id: Any) -> tuple[sql.Composable, list[Any]]:
    return sql.SQL("employee_id = %s"), [employee_id]


async def upload(
    conn: AsyncConnection[Any],
    root: Path,
    max_bytes: int,
    employee_id: Any,
    file: UploadFile,
    doc_kind: str,
    title: str,
) -> tuple[dict[str, Any], bool]:
    """(document, created). The same bytes of the same kind already uploaded for this
    employee give the existing document (created = False): stored once."""
    await ensure_visible(conn, employee_id)
    stored = await run_in_threadpool(files.store_stream, root, file.file, max_bytes)
    if doc_kind in IMAGE_ONLY_KINDS and stored.mime_type not in files.IMAGE_TYPES:
        raise AppError(
            422,
            "wrong_type_for_kind",
            f"A {doc_kind} must be a JPEG or PNG image.",
            {"doc_kind": doc_kind, "mime_type": stored.mime_type},
        )
    existing = await fetch_one(conn, _EXISTING, (employee_id, stored.sha256, doc_kind))
    if existing is not None:
        return public(existing), False
    row = await fetch_one(
        conn,
        _INSERT,
        (
            employee_id,
            doc_kind,
            title,
            files.sanitise_filename(file.filename, stored.mime_type),
            stored.mime_type,
            stored.size_bytes,
            stored.sha256,
            stored.storage_key,
        ),
    )
    assert row is not None  # noqa: S101 - INSERT ... RETURNING
    return public(row), True


async def get_row(conn: AsyncConnection[Any], document_id: Any) -> dict[str, Any]:
    row = await fetch_one(conn, _GET, (document_id,))
    if row is None:
        raise AppError(404, "not_found", "The document was not found.")
    return row


async def content_path(
    conn: AsyncConnection[Any], root: Path, document_id: Any
) -> tuple[Path, dict[str, Any]]:
    """The file to stream and its row; 404 when the row is not visible or the file is gone."""
    row = await get_row(conn, document_id)
    path = files.path_for(root, row["storage_key"])
    if path is None or not path.is_file():
        raise AppError(404, "not_found", "The document's file was not found.")
    return path, row


async def update(conn: AsyncConnection[Any], document_id: Any, version: str, changes: dict[str, Any]) -> dict:
    row = await apply_update(conn, ("hr", "documents"), document_id, version, changes, DOCUMENT_EDITABLE)
    return public(row)
