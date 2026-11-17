"""Master lists and pay scales: /api/v1/admin/masters/{master}, /pay-scales,
/pay-grades (spec 32 G). Resource 'masters'.

{master} is one of: designations, posts, employee_classes, employment_statuses,
quota_types, religions, leave_types, exam_levels, education_boards.
"""

import uuid
from typing import Annotated, Any

from fastapi import APIRouter, Body, Depends, Request
from fastapi.responses import JSONResponse

from app.approvals import run_or_request
from app.listing import run_list
from app.schemas.masters import (
    GenerateStepsArgs,
    MasterCreateArgs,
    MasterDeactivate,
    MasterPatch,
    MasterStatusArgs,
    MasterUpdateArgs,
    PayScaleCreate,
)
from app.security.deps import AuthContext, require
from app.services import masters

router = APIRouter(prefix="/api/v1/admin", tags=["admin: masters"])

MastersView = Annotated[AuthContext, Depends(require("masters", "view"))]
MastersCreate = Annotated[AuthContext, Depends(require("masters", "create"))]
MastersEdit = Annotated[AuthContext, Depends(require("masters", "edit"))]


# Pay scales (declared before /masters/{master} only for readability; paths differ) ----


@router.get("/pay-scales")
async def list_pay_scales(request: Request, auth: MastersView) -> dict[str, Any]:
    return await run_list(auth.conn, masters.PAY_SCALES, request.query_params)


@router.get("/pay-scales/{scale_id}/grades")
async def pay_scale_grades(scale_id: uuid.UUID, auth: MastersView) -> dict[str, Any]:
    """The scale, its grades and each grade's steps (hr.v_pay_grade_steps)."""
    return await masters.scale_grades(auth.conn, scale_id)


@router.post("/pay-scales", status_code=201, response_model=None)
async def create_pay_scale(body: PayScaleCreate, auth: MastersEdit) -> JSONResponse:
    return await run_or_request(auth, "masters", "create", "pay_scales.create", body, status_code=201)


@router.post("/pay-grades/{grade_id}/generate-steps", response_model=None)
async def generate_steps(grade_id: uuid.UUID, auth: MastersEdit) -> JSONResponse:
    args = GenerateStepsArgs(pay_grade_id=grade_id)
    return await run_or_request(
        auth, "masters", "edit", "pay_grades.generate_steps", args, record_id=grade_id
    )


# Generic masters ----------------------------------------------------------------------


@router.get("/masters/{master}")
async def list_items(master: str, request: Request, auth: MastersView) -> dict[str, Any]:
    """List pattern; fields code, name, active, sort_order."""
    return await run_list(auth.conn, masters.list_spec(master), request.query_params)


@router.get("/masters/{master}/{item_id}")
async def get_item(master: str, item_id: uuid.UUID, auth: MastersView) -> dict[str, Any]:
    return await masters.get_item(auth.conn, master, item_id)


@router.post("/masters/{master}", status_code=201, response_model=None)
async def create_item(
    master: str, auth: MastersCreate, body: Annotated[dict[str, Any], Body()]
) -> JSONResponse:
    values = masters.check_values(masters.master(master), body, creating=True)
    args = MasterCreateArgs(master=master, values=values)
    return await run_or_request(auth, "masters", "create", "masters.create", args, status_code=201)


@router.patch("/masters/{master}/{item_id}", response_model=None)
async def update_item(master: str, item_id: uuid.UUID, body: MasterPatch, auth: MastersEdit) -> JSONResponse:
    """The code never changes (422 'code_immutable')."""
    changes = masters.check_values(masters.master(master), dict(body.model_extra or {}), creating=False)
    args = MasterUpdateArgs(master=master, id=item_id, version=body.version, changes=changes)
    return await run_or_request(auth, "masters", "edit", "masters.update", args, record_id=item_id)


@router.post("/masters/{master}/{item_id}/deactivate", response_model=None)
async def deactivate_item(
    master: str, item_id: uuid.UUID, body: MasterDeactivate, auth: MastersEdit
) -> JSONResponse:
    masters.master(master)
    args = MasterStatusArgs(master=master, id=item_id, version=body.version)
    return await run_or_request(auth, "masters", "deactivate", "masters.deactivate", args, record_id=item_id)
