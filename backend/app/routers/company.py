"""Company Profile (specs/911_gap_11.md B).

Public, before sign-in (the sign-in page):
  GET  /api/v1/public/company           profile fields (no storage keys)
  GET  /api/v1/public/company/logo      the logo image (404 when none)
Administration (system_parameters view / edit):
  GET  /api/v1/admin/company            profile with version
  PATCH /api/v1/admin/company           {version, fields...}
  POST /api/v1/admin/company/logo       multipart 'file' (PNG / JPEG, at most 4 MB)
  POST /api/v1/admin/company/logo/remove
  GET  /api/v1/admin/company/signatures | /seals        active, in order
  POST /api/v1/admin/company/signatures                 multipart file, position_en, person_name, slots
  POST /api/v1/admin/company/seals                      multipart file, name_en, categories
  PATCH /api/v1/admin/company/{signatures|seals}/{id}   {version, ...}
  POST /api/v1/admin/company/{signatures|seals}/{id}/deactivate {version}
Any signed-in user:
  GET  /api/v1/company/images/{signature|seal}/{id}     the image
"""

import uuid
from typing import Annotated, Any, Literal

from fastapi import APIRouter, Depends, Form, Request, UploadFile
from fastapi.responses import FileResponse

from app.context import CtxDep
from app.db import DbDep
from app.schemas.common import changes_of
from app.schemas.company import Deactivate, ProfilePatch, SealPatch, SignaturePatch
from app.security.deps import AuthContext, CurrentUserDep, require
from app.services import company

router = APIRouter(prefix="/api/v1", tags=["company profile"])

View = Annotated[AuthContext, Depends(require("system_parameters", "view"))]
Edit = Annotated[AuthContext, Depends(require("system_parameters", "edit"))]
Kind = Literal["signatures", "seals"]
IMAGE_HEADERS = {"X-Content-Type-Options": "nosniff"}


def _root(request: Request) -> Any:
    return request.app.state.file_store


def _kind(kind: Kind) -> str:
    return "signature" if kind == "signatures" else "seal"


@router.get("/public/company")
async def public_company(ctx: CtxDep, db: DbDep) -> dict[str, Any]:
    async with db.transaction(ctx) as conn:
        return await company.public_profile(conn)


@router.get("/public/company/logo", response_model=None)
async def public_logo(request: Request, ctx: CtxDep, db: DbDep) -> FileResponse:
    async with db.transaction(ctx) as conn:
        path, mime = await company.public_logo(conn, _root(request))
    return FileResponse(
        path, media_type=mime, headers={**IMAGE_HEADERS, "Cache-Control": "public, max-age=300"}
    )


@router.get("/admin/company")
async def get_profile(auth: View) -> dict[str, Any]:
    return await company.profile(auth.conn)


@router.patch("/admin/company")
async def patch_profile(body: ProfilePatch, auth: Edit) -> dict[str, Any]:
    return await company.update_profile(auth.conn, body.version, changes_of(body))


@router.post("/admin/company/logo")
async def upload_logo(request: Request, file: UploadFile, auth: Edit) -> dict[str, Any]:
    return await company.set_logo(auth.conn, _root(request), file)


@router.post("/admin/company/logo/remove")
async def remove_logo(auth: Edit) -> dict[str, Any]:
    return await company.remove_logo(auth.conn)


@router.get("/admin/company/signatures")
async def list_signatures(auth: View) -> list[dict[str, Any]]:
    return await company.signatures(auth.conn)


@router.get("/admin/company/seals")
async def list_seals(auth: View) -> list[dict[str, Any]]:
    return await company.seals(auth.conn)


@router.post("/admin/company/signatures", status_code=201)
async def add_signature(
    request: Request,
    auth: Edit,
    file: UploadFile,
    position_en: Annotated[str, Form(min_length=1, max_length=120)],
    slots: Annotated[str, Form(min_length=1, max_length=2000)],
    person_name: Annotated[str | None, Form(max_length=120)] = None,
) -> dict[str, Any]:
    """slots: a JSON list of signature lines, e.g. ["Prepared by", "Approved by"]."""
    return await company.add_signature(auth.conn, _root(request), file, position_en, person_name, slots)


@router.post("/admin/company/seals", status_code=201)
async def add_seal(
    request: Request,
    auth: Edit,
    file: UploadFile,
    name_en: Annotated[str, Form(min_length=1, max_length=120)],
    categories: Annotated[str, Form(min_length=1, max_length=2000)],
) -> dict[str, Any]:
    """categories: a JSON list of document kinds, e.g. ["Letter", "Report"]."""
    return await company.add_seal(auth.conn, _root(request), file, name_en, categories)


@router.patch("/admin/company/signatures/{item_id}")
async def patch_signature(item_id: uuid.UUID, body: SignaturePatch, auth: Edit) -> dict[str, Any]:
    return await company.update_item(auth.conn, "signature", item_id, body.version, changes_of(body))


@router.patch("/admin/company/seals/{item_id}")
async def patch_seal(item_id: uuid.UUID, body: SealPatch, auth: Edit) -> dict[str, Any]:
    return await company.update_item(auth.conn, "seal", item_id, body.version, changes_of(body))


@router.post("/admin/company/{kind}/{item_id}/deactivate")
async def deactivate(kind: Kind, item_id: uuid.UUID, body: Deactivate, auth: Edit) -> dict[str, Any]:
    return await company.update_item(auth.conn, _kind(kind), item_id, body.version, {"is_active": False})


@router.get("/company/images/{kind}/{item_id}", response_model=None)
async def item_image(
    kind: Literal["signature", "seal"], item_id: uuid.UUID, request: Request, auth: CurrentUserDep
) -> FileResponse:
    path, mime = await company.image(auth.conn, _root(request), kind, item_id)
    return FileResponse(
        path, media_type=mime, headers={**IMAGE_HEADERS, "Cache-Control": "private, max-age=300"}
    )
