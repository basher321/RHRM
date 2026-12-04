"""Generic register API (spec 35): /api/v1/registers/{key} for the design's register
screens. Permissions come from each definition's resource; the database enforces every
business rule and the user's office scope."""

from typing import Any

from fastapi import APIRouter, Body, Request

from app.db import _SET_ENC_KEY, EncKeyNotConfiguredError
from app.errors import AppError
from app.security.deps import CurrentUserDep
from app.services import registers as eng
from app.services.register_defs import REGISTERS

router = APIRouter(prefix="/api/v1/registers", tags=["registers"])


def _reg(key: str) -> eng.Register:
    reg = REGISTERS.get(key)
    if reg is None:
        raise AppError(404, "not_found", f"Unknown register '{key}'.")
    return reg


@router.get("/{key}")
async def list_register(key: str, request: Request, auth: CurrentUserDep) -> dict[str, Any]:
    return await eng.list_rows(auth.conn, _reg(key), request.query_params)


@router.get("/{key}/{record_id}")
async def get_record(key: str, record_id: str, auth: CurrentUserDep) -> dict[str, Any]:
    reg = _reg(key)
    await eng.require(auth.conn, reg.resource, "view")
    return await eng.get_row(auth.conn, reg, record_id)


@router.post("/{key}", status_code=201)
async def create_record(
    key: str,
    request: Request,
    auth: CurrentUserDep,
    body: dict[str, Any] = Body(...),  # noqa: B008
) -> dict[str, Any]:
    reg = _reg(key)
    if reg.need_enc_key:
        settings = request.app.state.settings
        if settings.enc_key is None:
            raise EncKeyNotConfiguredError()
        await auth.conn.execute(_SET_ENC_KEY, (settings.enc_key.get_secret_value(),))
    return await eng.create_row(auth.conn, reg, body)


@router.patch("/{key}/{record_id}")
async def update_record(
    key: str,
    record_id: str,
    auth: CurrentUserDep,
    body: dict[str, Any] = Body(...),  # noqa: B008
) -> dict[str, Any]:
    return await eng.update_row(auth.conn, _reg(key), record_id, body)


@router.post("/{key}/{record_id}/{action}")
async def run_action(
    key: str,
    record_id: str,
    action: str,
    auth: CurrentUserDep,
    body: dict[str, Any] = Body(default={}),  # noqa: B008
) -> dict[str, Any]:
    return await eng.run_action(auth.conn, _reg(key), record_id, action, body)
