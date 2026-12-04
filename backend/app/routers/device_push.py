"""Device push (spec 36 B): POST /api/v1/devices/punches with header X-Device-Key.

The key is hashed and resolved with hr.resolve_device_key; the request's transaction then
acts as the 'svc_attendance' service account (attendance view + create only) and calls
hr.import_punches. No cookie or session is read on this route and it is exempt from CSRF.
Each device may send at most 60 requests per minute (kept in memory per process).
"""

from typing import Any

from fastapi import APIRouter, Header, Request

from app.context import CtxDep
from app.db import DbDep
from app.errors import AppError
from app.schemas.attendance import PushIn
from app.security import device_auth
from app.services import attendance as svc

router = APIRouter(prefix="/api/v1/devices", tags=["device push"])


@router.post("/punches")
async def push_punches(
    body: PushIn, request: Request, ctx: CtxDep, db: DbDep, x_device_key: str | None = Header(default=None)
) -> dict[str, Any]:
    if not x_device_key:
        raise AppError(401, "invalid_device_key", "The X-Device-Key header is missing or wrong.")
    async with db.transaction(ctx) as conn:
        device_id = await device_auth.resolve_device(conn, x_device_key.strip())
        if device_id is None:
            raise AppError(401, "invalid_device_key", "The X-Device-Key header is missing or wrong.")
        if not device_auth.allow_request(str(device_id)):
            raise AppError(429, "rate_limited", "Too many requests from this device; wait a minute.")
        device = await device_auth.act_as_gateway(conn, device_id)
        result = await svc.push(conn, device, body.rows)
    return {
        "import_id": result["id"],
        "rows_total": result["rows_total"],
        "inserted": result["rows_inserted"],
        "duplicates": result["rows_duplicate"],
        "unmatched": result["rows_unmatched"],
        "invalid": result["rows_invalid"],
    }
