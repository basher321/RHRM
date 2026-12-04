"""Company profile, signatures by position and company seals (specs/911_gap_11.md).

Images are stored in the file store by content (app/files.py) and only their keys are
kept in the tables. Removing the logo or deactivating a signature / seal clears or hides
the row; the file stays in the store (other rows may share it).
"""

import json
import uuid
from pathlib import Path
from typing import Any, LiteralString

from fastapi import UploadFile
from psycopg import AsyncConnection
from starlette.concurrency import run_in_threadpool

from app import files
from app.db import fetch_all, fetch_one
from app.errors import AppError
from app.schemas.company import SEAL_CATEGORIES, SLOTS
from app.updating import apply_update, with_version

MAX_IMAGE_BYTES = 4_000_000
PROFILE_FIELDS = frozenset(
    {
        "name_en",
        "name_bn",
        "short_name",
        "description_line",
        "dept_line",
        "address",
        "phone",
        "email",
        "website",
        "signin_headline",
        "signin_intro",
        "signin_slogan",
        "watermark",
    }
)
SIGNATURE_FIELDS = frozenset({"position_en", "person_name", "slots", "sort_order"})
SEAL_FIELDS = frozenset({"name_en", "categories", "sort_order"})
KINDS = {"signature": ("hr", "company_signatures"), "seal": ("hr", "company_seals")}

_PUBLIC: LiteralString = "SELECT * FROM hr.public_company_profile()"
_PUBLIC_LOGO: LiteralString = "SELECT storage_key, mime FROM hr.public_company_logo()"
_PROFILE: LiteralString = "SELECT * FROM hr.company_profile WHERE id = 1"
_SET_LOGO: LiteralString = (
    "UPDATE hr.company_profile SET logo_storage_key = %s, logo_mime = %s WHERE id = 1 RETURNING *"
)
_SIGNATURES: LiteralString = (
    "SELECT * FROM hr.company_signatures WHERE is_active ORDER BY sort_order, created_at"
)
_SEALS: LiteralString = "SELECT * FROM hr.company_seals WHERE is_active ORDER BY sort_order, created_at"
_ADD_SIGNATURE: LiteralString = (
    "INSERT INTO hr.company_signatures (position_en, person_name, storage_key, mime, slots, sort_order)"
    " VALUES (%s, %s, %s, %s, %s,"
    " (SELECT coalesce(max(sort_order), 0) + 10 FROM hr.company_signatures WHERE is_active)) RETURNING *"
)
_ADD_SEAL: LiteralString = (
    "INSERT INTO hr.company_seals (name_en, storage_key, mime, categories, sort_order)"
    " VALUES (%s, %s, %s, %s,"
    " (SELECT coalesce(max(sort_order), 0) + 10 FROM hr.company_seals WHERE is_active)) RETURNING *"
)
_IMAGE: dict[str, LiteralString] = {
    "signature": "SELECT storage_key, mime FROM hr.company_signatures WHERE id = %s",
    "seal": "SELECT storage_key, mime FROM hr.company_seals WHERE id = %s",
}


def _public_row(row: dict[str, Any]) -> dict[str, Any]:
    """A table row without its storage key, with its version."""
    out = with_version(row)
    out.pop("storage_key", None)
    out.pop("logo_storage_key", None)
    return out


async def public_profile(conn: AsyncConnection[Any]) -> dict[str, Any]:
    row = await fetch_one(conn, _PUBLIC)
    if row is None:
        raise AppError(
            404, "not_found", "The company profile is not set up (run db/seed/037_company_profile.sql)."
        )
    return row


async def public_logo(conn: AsyncConnection[Any], root: Path | None) -> tuple[Path, str]:
    row = await fetch_one(conn, _PUBLIC_LOGO)
    return _image_path(root, row)


def _image_path(root: Path | None, row: dict[str, Any] | None) -> tuple[Path, str]:
    if row is None or root is None:
        raise AppError(404, "not_found", "No image.")
    path = files.path_for(root, str(row["storage_key"]))
    if path is None or not path.is_file():
        raise AppError(404, "not_found", "The image file is missing from the file store.")
    return path, str(row["mime"])


async def profile(conn: AsyncConnection[Any]) -> dict[str, Any]:
    row = await fetch_one(conn, _PROFILE)
    if row is None:
        raise AppError(404, "not_found", "The company profile is not set up.")
    out = _public_row(row)
    out["has_logo"] = row["logo_storage_key"] is not None
    return out


async def update_profile(conn: AsyncConnection[Any], version: str, changes: dict[str, Any]) -> dict[str, Any]:
    if not changes:
        return await profile(conn)
    await apply_update(conn, ("hr", "company_profile"), 1, version, changes, PROFILE_FIELDS)  # type: ignore[arg-type]
    return await profile(conn)


async def _store_image(root: Path | None, file: UploadFile) -> files.StoredFile:
    if root is None:
        raise AppError(503, "store_not_configured", "The file store is not set up on this server.")
    stored = await run_in_threadpool(files.store_stream, root, file.file, MAX_IMAGE_BYTES)
    if stored.mime_type not in ("image/png", "image/jpeg"):
        raise AppError(415, "unsupported_type", "Only PNG and JPEG images are accepted.")
    return stored


async def set_logo(conn: AsyncConnection[Any], root: Path | None, file: UploadFile) -> dict[str, Any]:
    stored = await _store_image(root, file)
    await conn.execute(_SET_LOGO, (stored.storage_key, stored.mime_type))
    return await profile(conn)


async def remove_logo(conn: AsyncConnection[Any]) -> dict[str, Any]:
    await conn.execute(_SET_LOGO, (None, None))
    return await profile(conn)


async def signatures(conn: AsyncConnection[Any]) -> list[dict[str, Any]]:
    return [_public_row(r) for r in await fetch_all(conn, _SIGNATURES)]


async def seals(conn: AsyncConnection[Any]) -> list[dict[str, Any]]:
    return [_public_row(r) for r in await fetch_all(conn, _SEALS)]


def parse_list(raw: str, allowed: tuple[str, ...], name: str) -> list[str]:
    """A JSON list (or comma-separated text) of values from `allowed`, at least one."""
    try:
        value = json.loads(raw)
    except ValueError:
        value = [x.strip() for x in raw.split(",")]
    if (
        not isinstance(value, list)
        or not value
        or any(not isinstance(v, str) or v not in allowed for v in value)
    ):
        raise AppError(
            422, "validation_error", f"{name}: choose at least one of the listed values.", {name: allowed}
        )
    return list(dict.fromkeys(value))


async def add_signature(
    conn: AsyncConnection[Any],
    root: Path | None,
    file: UploadFile,
    position_en: str,
    person_name: str | None,
    slots: str,
) -> dict[str, Any]:
    chosen = parse_list(slots, SLOTS, "slots")
    stored = await _store_image(root, file)
    row = await fetch_one(
        conn,
        _ADD_SIGNATURE,
        (
            position_en.strip(),
            (person_name or "").strip() or None,
            stored.storage_key,
            stored.mime_type,
            chosen,
        ),
    )
    assert row is not None  # noqa: S101
    return _public_row(row)


async def add_seal(
    conn: AsyncConnection[Any], root: Path | None, file: UploadFile, name_en: str, categories: str
) -> dict[str, Any]:
    chosen = parse_list(categories, SEAL_CATEGORIES, "categories")
    stored = await _store_image(root, file)
    row = await fetch_one(conn, _ADD_SEAL, (name_en.strip(), stored.storage_key, stored.mime_type, chosen))
    assert row is not None  # noqa: S101
    return _public_row(row)


async def update_item(
    conn: AsyncConnection[Any], kind: str, item_id: uuid.UUID, version: str, changes: dict[str, Any]
) -> dict[str, Any]:
    allowed = (SIGNATURE_FIELDS if kind == "signature" else SEAL_FIELDS) | {"is_active"}
    return _public_row(await apply_update(conn, KINDS[kind], item_id, version, changes, allowed))


async def image(
    conn: AsyncConnection[Any], root: Path | None, kind: str, item_id: uuid.UUID
) -> tuple[Path, str]:
    return _image_path(root, await fetch_one(conn, _IMAGE[kind], (item_id,)))
