"""System parameters: /api/v1/admin/parameters (spec 32 E). Resource 'system_parameters'."""

from typing import Annotated, Any

from fastapi import APIRouter, Depends, Path, Request
from fastapi.responses import JSONResponse

from app.approvals import run_or_request
from app.listing import run_list
from app.schemas.params import ParamValueArgs, ParamValueIn
from app.security.deps import AuthContext, require
from app.services import params

router = APIRouter(prefix="/api/v1/admin/parameters", tags=["admin: settings"])

ParamsView = Annotated[AuthContext, Depends(require("system_parameters", "view"))]
ParamsEdit = Annotated[AuthContext, Depends(require("system_parameters", "edit"))]
ParamKey = Annotated[str, Path(min_length=1, max_length=100)]


@router.get("")
async def current_values(request: Request, auth: ParamsView) -> dict[str, Any]:
    """The value in force today for every key, globally and per office. Fields key,
    category (functional / financial / security / system), value_type, office, editable;
    e.g. ?f.category.eq=security lists one category."""
    return await run_list(auth.conn, params.CURRENT, request.query_params)


@router.get("/{param_key}/history")
async def history(param_key: ParamKey, request: Request, auth: ParamsView) -> dict[str, Any]:
    return await run_list(auth.conn, params.HISTORY, request.query_params, params.key_filter(param_key))


@router.post("/{param_key}/values", status_code=201, response_model=None)
async def add_value(param_key: ParamKey, body: ParamValueIn, auth: ParamsEdit) -> JSONResponse:
    """A new value from effective_from (office_id for an office override). Checked
    against the key's value_type; is_editable false -> 403. 202 when it needs approval."""
    definition = await params.meta(auth.conn, param_key)
    params.check_value(definition["value_type"], body.value)
    args = ParamValueArgs(param_key=param_key, **body.model_dump())
    return await run_or_request(
        auth,
        "system_parameters",
        "edit",
        "parameters.add_value",
        args,
        office_id=body.office_id,
        status_code=201,
    )
