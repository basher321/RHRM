"""The document file store (spec 33 E).

Files live outside the database, under RAKUB_FILE_STORE_DIR, named by their content:
    <root>/<sha256[0:2]>/<sha256[2:4]>/<sha256>
so the same bytes are stored once. hr.documents keeps the metadata and that relative
path (storage_key, always with '/').

Rules:
- The folder must exist, be writable and lie outside the project folder (and so outside
  any web root of this project); check_store() is called at application start and stops
  it with a clear message otherwise.
- At most max_upload_bytes (10 MB) are read; one byte more -> 413.
- The type comes from the first bytes only (PDF, JPEG, PNG); anything else -> 415. The
  client's file name and content type are never trusted.
- A new file is written to a temporary file in the store and then renamed into place
  (os.replace, atomic on the same disk), so a half-written file is never visible.
- File names are kept only as sanitised metadata; downloads are always attachments with
  X-Content-Type-Options: nosniff and Cache-Control: no-store.
"""

import hashlib
import os
import re
import tempfile
import unicodedata
from dataclasses import dataclass
from pathlib import Path
from typing import BinaryIO
from urllib.parse import quote

from app.config import REPO_DIR, Settings
from app.errors import AppError

CHUNK_BYTES = 1024 * 1024
PDF = "application/pdf"
JPEG = "image/jpeg"
PNG = "image/png"
_SIGNATURES = ((b"%PDF-", PDF), (b"\xff\xd8\xff", JPEG), (b"\x89PNG\r\n\x1a\n", PNG))
EXTENSIONS = {PDF: ".pdf", JPEG: ".jpg", PNG: ".png"}
IMAGE_TYPES = frozenset({JPEG, PNG})
_HEAD_BYTES = 8
_BAD_NAME_CHARS = set('<>:"/\\|?*')
_MAX_NAME = 120


class FileStoreError(RuntimeError):
    """The file store is not usable; the message says why (never contains file data)."""


def check_store(settings: Settings) -> Path:
    """The store's resolved root, or FileStoreError with a clear message."""
    root = settings.file_store_dir
    if root is None:
        raise FileStoreError(
            "RAKUB_FILE_STORE_DIR is not set. Point it to a folder outside the project "
            "(for example D:\\RHRM_files) that is included in the server backup."
        )
    if not root.is_absolute():
        raise FileStoreError(f"RAKUB_FILE_STORE_DIR must be an absolute path, not '{root}'.")
    resolved = root.resolve()
    if not resolved.is_dir():
        raise FileStoreError(f"RAKUB_FILE_STORE_DIR '{resolved}' does not exist or is not a folder.")
    project = REPO_DIR.resolve()
    if resolved == project or project in resolved.parents:
        raise FileStoreError(
            f"RAKUB_FILE_STORE_DIR '{resolved}' is inside the project folder '{project}'; "
            "use a folder outside it."
        )
    try:
        with tempfile.TemporaryFile(dir=resolved):
            pass
    except OSError:
        raise FileStoreError(f"RAKUB_FILE_STORE_DIR '{resolved}' is not writable.") from None
    return resolved


def detect_type(head: bytes) -> str | None:
    for signature, mime in _SIGNATURES:
        if head.startswith(signature):
            return mime
    return None


def storage_key_for(sha256: str) -> str:
    return f"{sha256[0:2]}/{sha256[2:4]}/{sha256}"


def path_for(root: Path, storage_key: str) -> Path | None:
    """The file's path, or None when the key would point outside the store."""
    if not re.fullmatch(r"[0-9a-f]{2}/[0-9a-f]{2}/[0-9a-f]{64}", storage_key):
        return None
    path = (root / storage_key).resolve()
    return path if root in path.parents else None


@dataclass(frozen=True, slots=True)
class StoredFile:
    storage_key: str
    sha256: str
    size_bytes: int
    mime_type: str
    newly_written: bool


def store_stream(root: Path, source: BinaryIO, max_bytes: int) -> StoredFile:
    """Reads the upload (blocking; call it in a thread), checks size and type, and stores
    it once by content. Raises AppError 413 / 415."""
    digest = hashlib.sha256()
    size = 0
    head = b""
    handle, temp_name = tempfile.mkstemp(dir=root, prefix=".upload-")
    temp = Path(temp_name)
    try:
        with os.fdopen(handle, "wb") as out:
            while True:
                chunk = source.read(CHUNK_BYTES)
                if not chunk:
                    break
                size += len(chunk)
                if size > max_bytes:
                    raise AppError(
                        413,
                        "file_too_large",
                        f"The file is larger than {max_bytes:,} bytes.",
                        {"max_bytes": max_bytes},
                    )
                if len(head) < _HEAD_BYTES:
                    head += chunk[: _HEAD_BYTES - len(head)]
                digest.update(chunk)
                out.write(chunk)
            out.flush()
            os.fsync(out.fileno())

        mime = detect_type(head)
        if mime is None:
            raise AppError(415, "unsupported_type", "Only PDF, JPEG and PNG files are accepted.")

        sha256 = digest.hexdigest()
        key = storage_key_for(sha256)
        final = root / key
        if final.is_file() and final.stat().st_size == size:
            return StoredFile(key, sha256, size, mime, newly_written=False)
        final.parent.mkdir(parents=True, exist_ok=True)
        os.replace(temp, final)
        return StoredFile(key, sha256, size, mime, newly_written=True)
    finally:
        # The temporary file of this upload only; gone already when it was renamed.
        if temp.exists():
            temp.unlink()


def sanitise_filename(name: str | None, mime: str) -> str:
    """The base name only, without path or control characters, at most 120 characters;
    'document.<ext>' when nothing usable is left. Bengali letters are kept."""
    base = (name or "").replace("\\", "/").rsplit("/", 1)[-1]
    base = unicodedata.normalize("NFC", base)
    base = "".join(ch for ch in base if ch.isprintable() and ch not in _BAD_NAME_CHARS)
    base = base.strip(" .")[:_MAX_NAME].strip(" .")
    return base or "document" + EXTENSIONS.get(mime, "")


def content_disposition(file_name: str) -> str:
    """attachment with an ASCII fallback name and the full UTF-8 name (RFC 6266)."""
    fallback = re.sub(r"[^A-Za-z0-9._-]", "_", file_name) or "document"
    return f"attachment; filename=\"{fallback}\"; filename*=UTF-8''{quote(file_name, safe='')}"


def download_headers(file_name: str) -> dict[str, str]:
    return {
        "Content-Disposition": content_disposition(file_name),
        "X-Content-Type-Options": "nosniff",
        "Cache-Control": "no-store",
    }
