"""Request models of the documents API (spec 33 E). The upload itself is a multipart
form (file, doc_kind, title); see routers/documents.py."""

from typing import Literal

from pydantic import Field

from app.schemas.common import Versioned

DocKind = Literal[
    "photo", "signature", "nid", "etin", "certificate", "appointment_letter", "office_order", "other"
]


class DocumentPatch(Versioned):
    title: str | None = Field(default=None, min_length=1, max_length=200)
    is_active: bool | None = None
