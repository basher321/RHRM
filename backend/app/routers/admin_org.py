"""Offices, departments and geography: /api/v1/admin/offices, /departments, /geo (spec 32 G).

Permissions: resource 'organisation' (view / create / edit); geography lists for any
signed-in user; the thana import needs masters 'edit' (checked again in hr.add_thana).
Every change goes through maker-checker when an approval rule applies (202).
"""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Depends, Request, UploadFile
from fastapi.responses import JSONResponse

from app.approvals import respond, run_or_request
from app.importing import read_table, rows_to_args
from app.listing import run_list
from app.schemas.common import ImportArgs, UpdateArgs, changes_of
from app.schemas.org import (
    CloseArgs,
    DepartmentCreate,
    DepartmentPatch,
    OfficeClose,
    OfficeCreate,
    OfficePatch,
)
from app.security.deps import AuthContext, CurrentUserDep, require
from app.services import org
from app.updating import check_fields

router = APIRouter(prefix="/api/v1", tags=["admin: organisation"])

OrgView = Annotated[AuthContext, Depends(require("organisation", "view"))]
OrgCreate = Annotated[AuthContext, Depends(require("organisation", "create"))]
OrgEdit = Annotated[AuthContext, Depends(require("organisation", "edit"))]
MastersEdit = Annotated[AuthContext, Depends(require("masters", "edit"))]


# Offices ------------------------------------------------------------------------------


@router.get("/admin/offices")
async def list_offices(request: Request, auth: OrgView) -> dict[str, Any]:
    """List pattern; fields code, name, level, parent, district, active, opened_on."""
    return await run_list(auth.conn, org.OFFICES, request.query_params)


@router.get("/admin/offices/tree")
async def office_tree(auth: OrgView, include_closed: bool = False) -> list[dict[str, Any]]:
    return await org.office_tree(auth.conn, include_closed)


@router.post("/admin/offices/import", response_model=None)
async def import_offices(auth: OrgCreate, file: UploadFile, commit: bool = False) -> JSONResponse:
    """CSV or Excel: office_code, name_en, name_bn, office_level, parent_code, district_code,
    address_line, phone, email, opened_on. commit=false (default) is a dry run."""
    rows = await read_table(file, org.OFFICE_CSV_COLUMNS)
    if not commit:
        return respond(await org.import_offices(auth.conn, rows, commit=False))
    return await run_or_request(
        auth, "organisation", "create", "offices.import", ImportArgs(rows=rows_to_args(rows))
    )


@router.get("/admin/offices/{office_id}")
async def get_office(office_id: uuid.UUID, auth: OrgView) -> dict[str, Any]:
    """With path and active child count."""
    return await org.get_office(auth.conn, office_id)


@router.post("/admin/offices", status_code=201, response_model=None)
async def create_office(body: OfficeCreate, auth: OrgCreate) -> JSONResponse:
    return await run_or_request(
        auth, "organisation", "create", "offices.create", body, office_id=body.parent_id, status_code=201
    )


@router.patch("/admin/offices/{office_id}", response_model=None)
async def update_office(office_id: uuid.UUID, body: OfficePatch, auth: OrgEdit) -> JSONResponse:
    changes = changes_of(body)
    check_fields(changes, org.OFFICE_EDITABLE)
    args = UpdateArgs(id=office_id, version=body.version, changes=changes)
    return await run_or_request(
        auth, "organisation", "edit", "offices.update", args, record_id=office_id, office_id=office_id
    )


@router.post("/admin/offices/{office_id}/close", response_model=None)
async def close_office(office_id: uuid.UUID, body: OfficeClose, auth: OrgEdit) -> JSONResponse:
    args = CloseArgs(id=office_id, version=body.version, closed_on=body.closed_on)
    return await run_or_request(
        auth, "organisation", "deactivate", "offices.close", args, record_id=office_id, office_id=office_id
    )


# Departments --------------------------------------------------------------------------


@router.get("/admin/departments")
async def list_departments(request: Request, auth: OrgView) -> dict[str, Any]:
    return await run_list(auth.conn, org.DEPARTMENTS, request.query_params)


@router.post("/admin/departments", status_code=201, response_model=None)
async def create_department(body: DepartmentCreate, auth: OrgCreate) -> JSONResponse:
    return await run_or_request(
        auth,
        "organisation",
        "create",
        "departments.create",
        body,
        office_id=body.office_id,
        status_code=201,
    )


@router.patch("/admin/departments/{department_id}", response_model=None)
async def update_department(department_id: uuid.UUID, body: DepartmentPatch, auth: OrgEdit) -> JSONResponse:
    changes = changes_of(body)
    check_fields(changes, org.DEPARTMENT_EDITABLE)
    args = UpdateArgs(id=department_id, version=body.version, changes=changes)
    action = "deactivate" if changes.get("is_active") is False else "edit"
    return await run_or_request(
        auth, "organisation", action, "departments.update", args, record_id=department_id
    )


# Geography ----------------------------------------------------------------------------


@router.get("/admin/geo/divisions")
async def list_divisions(request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    return await run_list(auth.conn, org.DIVISIONS, request.query_params)


@router.get("/admin/geo/districts")
async def list_districts(
    request: Request, auth: CurrentUserDep, division: uuid.UUID | None = None
) -> dict[str, Any]:
    where = org.parent_filter("geo_division_id", division) if division else None
    return await run_list(auth.conn, org.DISTRICTS, request.query_params, where)


@router.get("/admin/geo/thanas")
async def list_thanas(
    request: Request, auth: CurrentUserDep, district: uuid.UUID | None = None
) -> dict[str, Any]:
    where = org.parent_filter("geo_district_id", district) if district else None
    return await run_list(auth.conn, org.THANAS, request.query_params, where)


@router.post("/admin/geo/thanas/import", response_model=None)
async def import_thanas(auth: MastersEdit, file: UploadFile, commit: bool = False) -> JSONResponse:
    """CSV or Excel: district_code, name_en, name_bn, code. commit=false (default) is a dry run."""
    rows = await read_table(file, org.THANA_CSV_COLUMNS)
    if not commit:
        return respond(await org.import_thanas(auth.conn, rows, commit=False))
    return await run_or_request(
        auth, "masters", "create", "thanas.import", ImportArgs(rows=rows_to_args(rows))
    )
