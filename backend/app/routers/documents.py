"""Employee documents: /api/v1/employees/{id}/documents and /api/v1/documents (spec 33 E).

Upload needs employee_records 'edit' (the database also needs 'create' and the employee
in scope). Reading follows row-level security: a document the user cannot see is 404.
Content is always an attachment with nosniff and no-store (app/files.py).
"""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Form, Request, UploadFile
from fastapi.encoders import jsonable_encoder
from fastapi.responses import FileResponse, JSONResponse

from app import files
from app.listing import run_list
from app.schemas.common import changes_of
from app.schemas.documents import DocKind, DocumentPatch
from app.security.deps import AuthContext, CurrentUserDep, require
from app.services import documents

router = APIRouter(prefix="/api/v1", tags=["documents"])

View = Annotated[AuthContext, Depends(require("employee_records", "view"))]
Edit = Annotated[AuthContext, Depends(require("employee_records", "edit"))]


def _store(request: Request) -> tuple[Any, int]:
    return request.app.state.file_store, request.app.state.settings.max_upload_bytes


@router.post("/employees/{employee_id}/documents", status_code=201, response_model=None)
async def upload(
    employee_id: uuid.UUID,
    request: Request,
    auth: Edit,
    file: UploadFile,
    doc_kind: Annotated[DocKind, Form()],
    title: Annotated[str, Form(min_length=1, max_length=200)],
) -> JSONResponse:
    """multipart: file, doc_kind, title. Type from the content (PDF, JPEG, PNG; else 415);
    over 10 MB gives 413. The same bytes uploaded again for this employee and kind return
    the existing document (200)."""
    root, max_bytes = _store(request)
    document, created = await documents.upload(auth.conn, root, max_bytes, employee_id, file, doc_kind, title)
    return JSONResponse(jsonable_encoder(document), status_code=201 if created else 200)


@router.get("/employees/{employee_id}/documents")
async def list_documents(employee_id: uuid.UUID, request: Request, auth: View) -> dict[str, Any]:
    """List pattern; fields kind, title, mime, active, uploaded."""
    return await run_list(
        auth.conn, documents.DOCUMENTS, request.query_params, documents.employee_filter(employee_id)
    )


@router.get("/documents/{document_id}")
async def get_document(document_id: uuid.UUID, auth: CurrentUserDep) -> dict[str, Any]:
    """Metadata of a document the user can see (row-level security), else 404."""
    return documents.public(await documents.get_row(auth.conn, document_id))


@router.get("/documents/{document_id}/content", response_model=None)
async def document_content(document_id: uuid.UUID, request: Request, auth: CurrentUserDep) -> FileResponse:
    """The file as an attachment (Content-Type from the row, nosniff, no-store)."""
    root, _ = _store(request)
    path, row = await documents.content_path(auth.conn, root, document_id)
    return FileResponse(path, media_type=row["mime_type"], headers=files.download_headers(row["file_name"]))


@router.patch("/documents/{document_id}")
async def update_document(document_id: uuid.UUID, body: DocumentPatch, auth: Edit) -> dict[str, Any]:
    """title and is_active (no document is ever deleted)."""
    return await documents.update(auth.conn, document_id, body.version, changes_of(body))
